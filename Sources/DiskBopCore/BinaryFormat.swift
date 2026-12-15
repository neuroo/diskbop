//
//  BinaryFormat.swift
//  DiskBopCore
//

import Foundation

/// The primitives every one of DiskBop's file formats is written with: the
/// index, the media table, a directory snapshot, the change log and a disk map
/// are all a magic number, a version, then values end to end.
///
/// Reading is deliberately *not* shared. Each format answers a truncated file
/// differently and means it: a disk map throws, because somebody sent that
/// file; a media table returns nil, because Spotlight can rebuild it; the
/// index throws so the app rescans. One reader would flatten the interesting
/// part away.
extension Data {

    /// One value, in the machine's own byte order. These files never leave the
    /// Mac that wrote them, except a disk map — which carries a magic number
    /// and a checksum and is refused rather than reinterpreted.
    mutating func appendRaw<T>(_ value: T) {
        Swift.withUnsafeBytes(of: value) { append(contentsOf: $0) }
    }

    /// A length and then the bytes, so a string needs no terminator and can
    /// contain anything.
    mutating func appendString(_ value: String) {
        let bytes = Array(value.utf8)
        appendRaw(UInt32(bytes.count))
        append(contentsOf: bytes)
    }
}

/// Names are one packed block of bytes with an offset and a length per node,
/// so a scan of a million files makes one allocation rather than a million
/// `String`s.
extension ContiguousArray where Element == UInt8 {

    /// The `length` bytes at `start`, as text.
    ///
    /// Decoding, not `String(bytes:encoding:)`: a name the filesystem accepted
    /// but that is not valid UTF-8 still has to be shown, as replacement
    /// characters, rather than becoming a nameless row.
    func text(at start: Int, length: Int) -> String {
        guard length > 0, start >= 0, start + length <= count else { return "" }
        return withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return "" }
            // swiftlint:disable:next optional_data_string_conversion
            return String(decoding: UnsafeBufferPointer(start: base + start, count: length), as: UTF8.self)
        }
    }
}
