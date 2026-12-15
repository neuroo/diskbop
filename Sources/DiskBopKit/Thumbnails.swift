//
//  Thumbnails.swift
//  DiskBop
//

import AppKit
import QuickLookThumbnailing

/// Previews for what is on screen, and nothing else.
///
/// This is one of the two places DiskBop looks inside a file, and the rules
/// around it are the reason the privacy promise survives having a picture in
/// it:
///
/// - Only for cells on screen and one row either side. Scrolling away cancels.
/// - Held in memory, capped, and never written to disk.
/// - Never for a file that lives only in iCloud, because generating a preview
///   would download it — which is the owner's decision and their bandwidth.
/// - One at a time on a spinning disk, so the Reel does not turn a hard drive
///   into a seek storm.
@MainActor
final class Thumbnails {

    /// Whichever comes first.
    static let maximumBytes = 200 * 1_048_576
    static let maximumImages = 2_000

    private var cache: [Key: NSImage] = [:]
    private var order: [Key] = []
    private var bytes = 0
    private var inFlight: [Key: Task<Void, Never>] = [:]
    /// On a hard disk, requests are issued one at a time in scroll order.
    private var isSerial = false
    private var queue: [Key] = []

    struct Key: Hashable, Sendable {
        let path: String
        let size: Int
    }

    /// How many requests have been issued, for the policy tests: the rule that
    /// a dataless item is never asked about is only worth having if something
    /// checks it.
    private(set) var requestCount = 0

    func setSerial(_ serial: Bool) { isSerial = serial }

    func image(for key: Key) -> NSImage? { cache[key] }

    /// Asks for one, unless it is already held, already asked for, or must
    /// never be asked for at all.
    func request(
        path: String,
        size: CGFloat,
        scale: CGFloat = 2,
        isCloudOnly: Bool,
        onReady: @escaping @MainActor () -> Void
    ) {
        guard !isCloudOnly else { return }
        let key = Key(path: path, size: Int(size))
        guard cache[key] == nil, inFlight[key] == nil else { return }

        if isSerial, !inFlight.isEmpty {
            if !queue.contains(key) { queue.append(key) }
            return
        }
        issue(key, size: size, scale: scale, onReady: onReady)
    }

    private func issue(
        _ key: Key,
        size: CGFloat,
        scale: CGFloat,
        onReady: @escaping @MainActor () -> Void
    ) {
        requestCount += 1
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(filePath: key.path),
            size: CGSize(width: size, height: size),
            scale: scale,
            representationTypes: .thumbnail
        )
        inFlight[key] = Task { [weak self] in
            // Keep the Quick Look representation on its callback queue. Only the
            // immutable pixels cross to the main actor, where AppKit owns the image.
            let pixels: CGImage? = await withCheckedContinuation { continuation in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable result, _ in
                    continuation.resume(returning: result?.cgImage)
                }
            }
            guard !Task.isCancelled else { return }
            let image = pixels.map { NSImage(cgImage: $0, size: .zero) }
            self?.finish(key, image: image, size: size, scale: scale, onReady: onReady)
        }
    }

    private func finish(
        _ key: Key,
        image: NSImage?,
        size: CGFloat,
        scale: CGFloat,
        onReady: @escaping @MainActor () -> Void
    ) {
        inFlight[key] = nil
        if let image {
            store(image, for: key)
            onReady()
        }
        // On a hard disk the next one starts only now.
        if isSerial, let next = queue.first {
            queue.removeFirst()
            issue(next, size: size, scale: scale, onReady: onReady)
        }
    }

    /// Stops asking for one that has scrolled away.
    func cancel(path: String, size: CGFloat) {
        let key = Key(path: path, size: Int(size))
        inFlight[key]?.cancel()
        inFlight[key] = nil
        queue.removeAll { $0 == key }
    }

    func cancelAll() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        queue.removeAll()
    }

    private func store(_ image: NSImage, for key: Key) {
        let cost = Int(image.size.width * image.size.height * 4)
        cache[key] = image
        order.append(key)
        bytes += cost
        // Oldest out first. A cap that is never reached is a cap nobody has
        // tested, so this is the same code path in every session.
        while bytes > Self.maximumBytes || order.count > Self.maximumImages {
            guard let oldest = order.first else { break }
            order.removeFirst()
            if let dropped = cache.removeValue(forKey: oldest) {
                bytes -= Int(dropped.size.width * dropped.size.height * 4)
            }
        }
    }
}
