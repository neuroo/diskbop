//
//  BinaryFormat.swift
//  DiskBopCore
//

import Foundation

/// The primitives every one of DiskBop's file formats is written with.
///
/// The index, the media table, a directory snapshot, the change log and a disk
/// map are all the same idea — a magic number, a version, then values end to
/// end — and each of them had grown its own private copy of these two
/// functions. Five copies of a byte layout is five chances for one of them to
/// start writing a length as a `UInt16`.
///
/// Reading is deliberately *not* shared. Each format answers a truncated file
/// differently and means it: a disk map throws, because somebody sent that file
/// and should be told it is damaged; a media table returns nil, because it is a
/// cache that can be rebuilt from Spotlight; the index throws its own error so
/// the app can rescan. One reader would have to flatten those into a single
/// answer, and the answer is the interesting part.
extension Data {

    /// One value, in the machine's own byte order.
    ///
    /// These files never leave the Mac that wrote them — except a disk map,
    /// which carries its magic number and a checksum and is refused rather
    /// than reinterpreted if it arrives from anywhere unexpected.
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

/// Names are stored as one packed block of bytes with an offset and a length
/// per node, so a scan of a million files makes one allocation rather than a
/// million `String`s. Three places turned those back into text and each had
/// its own copy of the decoding — including the rule below, which is the part
/// worth having in one place.
extension ContiguousArray where Element == UInt8 {

    /// The `length` bytes at `start`, as text.
    ///
    /// Decoding, not `String(bytes:encoding:)`: a name the filesystem accepted
    /// but that is not valid UTF-8 still has to be shown, as replacement
    /// characters, rather than becoming a nameless row somebody cannot act on.
    func text(at start: Int, length: Int) -> String {
        guard length > 0, start >= 0, start + length <= count else { return "" }
        return withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return "" }
            // swiftlint:disable:next optional_data_string_conversion
            return String(decoding: UnsafeBufferPointer(start: base + start, count: length), as: UTF8.self)
        }
    }
}
