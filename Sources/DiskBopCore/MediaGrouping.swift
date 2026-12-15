//
//  MediaGrouping.swift
//  DiskBop
//

import Foundation

/// Stacks: items that belong together closely enough to be shown as one cell.
///
/// Two kinds, and neither of them looks at a picture. A burst is shots
/// within three seconds of each other on the same camera. Same shot, other
/// sizes is one base name with several extensions or copies beside it. Both
/// are stated as what they are wherever they appear, because "the same
/// picture" is a claim DiskBop cannot make and does not make.
public enum MediaGrouping {

    /// The gap inside a burst. Three seconds is what a finger on a shutter
    /// produces; anything longer is two decisions.
    public static let burstGap: TimeInterval = 3

    /// Fewer than this and it is not a burst, it is two photos.
    public static let burstMinimum = 3

    public struct Stack: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case burst
            case sameShot
        }

        public let kind: Kind
        /// The biggest member, which is the one the cell shows.
        public let leader: Int32
        public let members: [Int32]

        public var id: Int32 { leader }
        public var count: Int { members.count }
    }

    private struct Capture {
        let camera: Int32
        let taken: Int32
        let position: Int
    }

    /// Runs of shots taken within three seconds of each other on one camera.
    public static func bursts(in set: MediaSet) -> [Stack] {
        var dated: [Capture] = []
        for (position, item) in set.items.enumerated() {
            guard !item.isVideo, let entry = item.entry, entry.hasTaken else { continue }
            dated.append(Capture(camera: entry.camera, taken: entry.taken, position: position))
        }
        dated.sort {
            if $0.camera != $1.camera { return $0.camera < $1.camera }
            return $0.taken < $1.taken
        }

        var stacks: [Stack] = []
        var start = 0
        while start < dated.count {
            var end = start + 1
            while end < dated.count, dated[end].camera == dated[start].camera {
                // Widen each timestamp before subtracting across decades.
                let gap = TimeInterval(dated[end].taken) - TimeInterval(dated[end - 1].taken)
                if gap > burstGap { break }
                end += 1
            }
            if end - start >= burstMinimum {
                let positions = dated[start..<end].lazy.map(\.position)
                stacks.append(stack(.burst, positions: positions, in: set))
            }
            start = end
        }
        return stacks
    }

    /// Files whose names differ only by extension or by a copy suffix.
    ///
    /// "IMG_1234.HEIC", "IMG_1234.jpg" and "IMG_1234 (1).jpg" are one group.
    /// A different picture that happens to be called the same thing is in it
    /// too, and the note under the grid says so.
    public static func sameShot(in set: MediaSet) -> [Stack] {
        // Sorted by a hash of the folded name rather than collected into a
        // dictionary of arrays. Building "img_1234" as a String for every
        // photo on a disk, and an array per name to put it in, was a hundred
        // and forty milliseconds of a screen that had not drawn yet — nearly
        // all of it allocation. A collision would group two pictures that are
        // not related, which is the mistake this lens already warns about in
        // so many words.
        var keyed = set.items.indices.map { (key: baseKey(of: set.items[$0].name), item: $0) }
        keyed.sort { $0.key < $1.key }

        var stacks: [Stack] = []
        var start = 0
        while start < keyed.count {
            var end = start + 1
            while end < keyed.count, keyed[end].key == keyed[start].key { end += 1 }
            if end - start > 1 {
                let positions = keyed[start..<end].lazy.map(\.item)
                stacks.append(stack(.sameShot, positions: positions, in: set))
            }
            start = end
        }
        return stacks.sorted { $0.count > $1.count }
    }

    /// "IMG_1234 (1).jpg" → "img_1234", in words.
    ///
    /// The readable half of the pair: `baseKey` is what the grouping actually
    /// runs on, and this is what a person reads. They must agree, and
    /// `BaseKeyTests` holds them to it.
    public static func baseName(of name: String) -> String {
        var base = Substring(name)
        if let dot = base.lastIndex(of: "."), dot != base.startIndex {
            base = base[base.startIndex..<dot]
        }
        var text = String(base).lowercased()
        while true {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") {
                let inside = trimmed[
                    trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)
                ]
                if !inside.isEmpty, inside.allSatisfy(\.isNumber) {
                    text = String(trimmed[trimmed.startIndex..<open])
                    continue
                }
            }
            // " copy", and the " copy 2" that the second one gets.
            var head = Substring(trimmed)
            if let space = head.lastIndex(of: " "),
               head[head.index(after: space)...].allSatisfy(\.isNumber),
               head.index(after: space) != head.endIndex {
                head = head[head.startIndex..<space]
            }
            if head.hasSuffix(" copy") {
                text = String(head.dropLast(" copy".count))
                continue
            }
            return trimmed
        }
    }

    /// The same name `baseName` produces, as a number, without building it.
    ///
    /// One pass over the name's own bytes: the extension is dropped, ASCII is
    /// folded to lower case, and a trailing " (2)", " copy" or " copy 2" is
    /// skipped the way the readable version skips it. Nothing is allocated —
    /// building one String per photo was most of the cost of the lens.
    static func baseKey(of name: String) -> UInt64 {
        let utf8 = name.utf8
        if let key = utf8.withContiguousStorageIfAvailable(key) { return key }
        return Array(name.utf8).withUnsafeBufferPointer(key)
    }

    private static func key(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        // Everything after the last dot is the extension, unless the name
        // begins with it.
        var end = bytes.count
        var index = bytes.count - 1
        while index > 0 {
            if bytes[index] == UInt8(ascii: ".") {
                end = index
                break
            }
            index -= 1
        }
        end = trimmedCopySuffix(bytes, end: end)

        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for offset in 0..<end {
            let byte = bytes[offset]
            hash ^= UInt64(byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// Where the name ends once " (2)", " copy" and " copy 2" are taken off
    /// it. Indices only: nothing is copied to do this.
    private static func trimmedCopySuffix(_ bytes: UnsafeBufferPointer<UInt8>, end: Int) -> Int {
        var end = end
        while true {
            while end > 0, bytes[end - 1] == UInt8(ascii: " ") { end -= 1 }

            if end > 0, bytes[end - 1] == UInt8(ascii: ")") {
                var open = end - 2
                var digits = 0
                while open >= 0, bytes[open] >= 0x30, bytes[open] <= 0x39 {
                    digits += 1
                    open -= 1
                }
                if digits > 0, open >= 0, bytes[open] == UInt8(ascii: "(") {
                    end = open
                    continue
                }
            }

            // A trailing number, which is the "2" of " copy 2".
            var head = end
            while head > 0, bytes[head - 1] >= 0x30, bytes[head - 1] <= 0x39 { head -= 1 }
            while head > 0, bytes[head - 1] == UInt8(ascii: " ") { head -= 1 }
            let copy = Array(" copy".utf8)
            guard head >= copy.count else { return end }
            var matches = true
            for offset in 0..<copy.count {
                let byte = bytes[head - copy.count + offset]
                if (byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte) != copy[offset] {
                    matches = false
                    break
                }
            }
            guard matches else { return end }
            end = head - copy.count
        }
    }

    private static func stack(
        _ kind: Stack.Kind, positions: some Collection<Int>, in set: MediaSet
    ) -> Stack {
        var leader: Int32 = 0
        var largest = Int64.min
        var members: [Int32] = []
        members.reserveCapacity(positions.count)
        for position in positions {
            let item = set.items[position]
            if item.allocated > largest || members.isEmpty {
                largest = item.allocated
                leader = item.node
            }
            members.append(item.node)
        }
        return Stack(kind: kind, leader: leader, members: members)
    }

    /// Whether a name looks like something macOS, CleanShot or Kap produced.
    ///
    /// Spotlight's own mark is the first test and this is the second, because
    /// a disk macOS has not indexed still has screenshots on it.
    ///
    /// Done on bytes rather than with `String.contains`, which compares by
    /// Unicode equivalence and costs about three hundred nanoseconds a call —
    /// twenty markers over two hundred thousand files was a second and a half
    /// of somebody's afternoon. Names that are not plain ASCII take the slow,
    /// correct path, because a filename on a Mac is decomposed and a marker
    /// written here is not.
    public static func looksLikeScreenCapture(_ name: String) -> Bool {
        var isPlain = true
        for byte in name.utf8 where byte >= 0x80 {
            isPlain = false
            break
        }
        if matchesASCII(name.utf8) { return true }
        guard !isPlain else { return false }

        let lowered = name.lowercased()
        return accentedMarks.contains { lowered.contains($0) }
    }

    /// The markers that are plain ASCII, lowercased.
    private static let asciiMarks: [[UInt8]] = [
        "screenshot", "screen shot", "screen recording", "screen-recording",
        "captur", "bildschirm", "schermafbeelding", "grabaci", "cleanshot", "kap-",
    ].map { Array($0.utf8) }

    /// The ones that are not, which only a name that is not plain ASCII can
    /// match anyway.
    private static let accentedMarks = [
        "capture d'écran", "capture d’écran", "captura de pantalla",
        "skärmavbild", "スクリーンショット", "屏幕快照", "螢幕截圖",
    ]

    /// Case-insensitive for ASCII, which is all these markers are.
    ///
    /// Over the name's own storage, so a scan of two hundred thousand files
    /// allocates nothing at all.
    private static func matchesASCII(_ haystack: String.UTF8View) -> Bool {
        let name = haystack
        if let found = name.withContiguousStorageIfAvailable(search) { return found }
        // A String that will not lend out its bytes is rare; copying one is
        // cheaper than being wrong about it.
        return Array(haystack).withUnsafeBufferPointer(search)
    }

    private static func search(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !bytes.isEmpty else { return false }
        for mark in asciiMarks where bytes.count >= mark.count {
            let last = bytes.count - mark.count
            var start = 0
            while start <= last {
                var offset = 0
                while offset < mark.count {
                    let byte = bytes[start + offset]
                    let folded = byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte
                    if folded != mark[offset] { break }
                    offset += 1
                }
                if offset == mark.count { return true }
                start += 1
            }
        }
        return false
    }
}
