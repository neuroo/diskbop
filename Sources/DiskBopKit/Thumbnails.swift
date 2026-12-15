//
//  Thumbnails.swift
//  DiskBop
//

import AppKit
import QuickLookThumbnailing

/// A visible cell owns one subscription. Requests for the same file and
/// resolution share work, but each cell receives its own completion.
@MainActor
final class Thumbnails {
    static let maximumBytes = 48 * 1_048_576
    static let maximumImages = 384
    static let parallelRequests = 4

    struct Key: Hashable, Sendable {
        let path: String
        let size: Int
        let fileID: UInt64
        let modified: Int32
        let logical: Int64
    }

    struct Subscription {
        fileprivate let key: Key
        fileprivate let id: UInt64
    }

    typealias Completion = @MainActor @Sendable (CGImage?) -> Void
    typealias Cancel = @MainActor () -> Void
    typealias Loader = @MainActor (Key, @escaping Completion) -> Cancel
    typealias Ready = @MainActor (NSImage) -> Void

    private struct Job {
        let id: UInt64
        var waiting: [UInt64: Ready]
        var cancel: Cancel?
    }

    private struct Cached {
        let image: NSImage
        let bytes: Int
    }

    private let load: Loader
    private var cache: [Key: Cached] = [:]
    private var order: [Key] = []
    private(set) var bytes = 0
    private var jobs: [Key: Job] = [:]
    private var queue: [Key] = []
    private var active = 0
    private var sequence: UInt64 = 0
    private var maximumActive = parallelRequests
    private(set) var requestCount = 0

    init(loader: Loader? = nil) {
        load = loader ?? Self.quickLook
    }

    func setSerial(_ serial: Bool) {
        maximumActive = serial ? 1 : Self.parallelRequests
        pump()
    }

    @discardableResult
    func request(_ key: Key, isCloudOnly: Bool, onReady: @escaping Ready) -> Subscription? {
        guard !isCloudOnly else { return nil }
        if let held = cache[key] {
            onReady(held.image)
            return nil
        }
        sequence &+= 1
        let subscription = Subscription(key: key, id: sequence)
        if jobs[key] == nil {
            jobs[key] = Job(id: sequence, waiting: [:])
            queue.append(key)
        }
        jobs[key]?.waiting[sequence] = onReady
        pump()
        return subscription
    }

    private func pump() {
        while active < maximumActive, let key = queue.first {
            queue.removeFirst()
            guard let id = jobs[key]?.id else { continue }
            requestCount += 1
            active += 1
            let cancel = load(key) { [weak self] pixels in
                self?.finish(key, id: id, pixels: pixels)
            }
            if jobs[key]?.id == id { jobs[key]?.cancel = cancel }
        }
    }

    private func finish(_ key: Key, id: UInt64, pixels: CGImage?) {
        // Quick Look can finish after cancellation, even after a new request
        // for the same path has started.
        guard let job = jobs[key], job.id == id else { return }
        jobs[key] = nil
        active -= 1
        if let pixels {
            let image = NSImage(cgImage: pixels, size: .zero)
            store(image, bytes: pixels.bytesPerRow * pixels.height, for: key)
            for ready in job.waiting.values { ready(image) }
        }
        pump()
    }

    func cancel(_ subscription: Subscription?) {
        guard let subscription else { return }
        let key = subscription.key
        guard jobs[key]?.waiting.removeValue(forKey: subscription.id) != nil,
              jobs[key]?.waiting.isEmpty == true else { return }
        let job = jobs.removeValue(forKey: key)
        if let cancel = job?.cancel {
            active -= 1
            cancel()
            pump()
        } else {
            queue.removeAll { $0 == key }
        }
    }

    func clear() {
        let pending = jobs.values.compactMap(\.cancel)
        jobs.removeAll()
        queue.removeAll()
        active = 0
        cache.removeAll()
        order.removeAll()
        bytes = 0
        for cancel in pending { cancel() }
    }

    /// Charge the decoded pixel rows including padding. AppKit's size in
    /// points can undercount the backing storage fourfold on Retina displays.
    private func store(_ image: NSImage, bytes cost: Int, for key: Key) {
        guard cost <= Self.maximumBytes else { return }
        while bytes + cost > Self.maximumBytes || order.count >= Self.maximumImages {
            guard let oldest = order.first else { break }
            order.removeFirst()
            bytes -= cache.removeValue(forKey: oldest)?.bytes ?? 0
        }
        cache[key] = Cached(image: image, bytes: cost)
        order.append(key)
        bytes += cost
    }

    private static func quickLook(_ key: Key, complete: @escaping Completion) -> Cancel {
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(filePath: key.path),
            size: CGSize(width: key.size, height: key.size),
            scale: 2,
            representationTypes: .thumbnail
        )
        // Only immutable pixels leave the Quick Look callback queue.
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable result, _ in
            let pixels = result?.cgImage
            Task { @MainActor in complete(pixels) }
        }
        return { QLThumbnailGenerator.shared.cancel(request) }
    }
}
