//
//  AttributeRecords.swift
//  DiskBopCore
//

import Darwin

/// The attribute request DiskBop makes of `getattrlistbulk`, and the reader
/// that walks the records it writes back.
///
/// One syscall returns hundreds of entries with their metadata already
/// attached, which is the whole reason the scanner is fast: `readdir` plus a
/// `stat` per entry is one syscall per file, and a directory of ten thousand
/// files costs ten thousand round trips instead of a few dozen.
///
/// Nothing here reads file *contents*, and nothing materialises a cloud
/// placeholder — a dataless file reports its logical size and `SF_DATALESS`
/// without being downloaded, which is exactly what a scanner must not do by
/// accident.
enum AttributeRequest {

    /// Bit order is fixed by `<sys/attr.h>`, and so is the order the kernel
    /// packs values in, which is why the offsets below can be constants.
    static let common: UInt32 = {
        var bits = UInt32(ATTR_CMN_RETURNED_ATTRS)
        bits |= UInt32(ATTR_CMN_NAME)
        bits |= UInt32(ATTR_CMN_DEVID)
        bits |= UInt32(ATTR_CMN_OBJTYPE)
        bits |= UInt32(ATTR_CMN_MODTIME)
        bits |= UInt32(ATTR_CMN_FLAGS)
        bits |= UInt32(ATTR_CMN_FILEID)
        bits |= UInt32(ATTR_CMN_ERROR)
        return bits
    }()

    /// Logical and allocated sizes are kept apart all the way through, because
    /// a compressed, sparse or cloud-only file has two very different answers
    /// and only one of them is disk space.
    static let file: UInt32 = {
        var bits = UInt32(ATTR_FILE_LINKCOUNT)
        bits |= UInt32(ATTR_FILE_TOTALSIZE)
        bits |= UInt32(ATTR_FILE_ALLOCSIZE)
        return bits
    }()

    /// Two files that were duplicated in Finder share one set of bytes until
    /// one of them is edited. Trashing either frees nothing, and an analyzer
    /// that adds both sizes overstates what is on the disk.
    ///
    /// The clone id says which bytes are shared and is genuinely free: asking
    /// for it changes the scan by nothing measurable. Its companion,
    /// `ATTR_CMNEXT_CLONE_REFCNT`, is **not** — measured at 2,120,000
    /// entries/s without it and 1,220,000 with it, on the same tree, on the
    /// same machine, three runs each. APFS evidently has to go and count. So
    /// DiskBop asks for the id and counts the copies it can actually see,
    /// which is the number a person cares about anyway.
    ///
    /// These live in `forkattr`, not `commonattr`, and the kernel packs them
    /// **after** the file group, which is why the offset depends on whether
    /// the entry has one.
    static let fork = UInt32(ATTR_CMNEXT_CLONEID)

    static func list() -> attrlist {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = common
        list.fileattr = file
        list.forkattr = fork
        return list
    }

    /// `FSOPT_PACK_INVAL_ATTRS` fixes the layout of the common group, so an
    /// attribute a filesystem cannot answer arrives as zeroes rather than
    /// shifting everything after it. `FSOPT_NOFOLLOW` keeps a symlink a
    /// symlink: DiskBop reports links, it never walks through them into a
    /// tree it would then count twice.
    static let options = UInt64(FSOPT_PACK_INVAL_ATTRS | FSOPT_NOFOLLOW)
}

/// Byte offsets into one record, measured rather than assumed: see
/// `AttributeLayoutTests`, which checks every field against `lstat` on a
/// fixture built for the purpose.
///
/// Two things about the packing are not what the header's bit order suggests,
/// and both are load-bearing:
///
/// - `ATTR_CMN_ERROR` is written **second**, straight after the returned-attribute
///   set, not at its bit position near the end of the common group. An entry
///   that failed has only those two fields, so they have to come first.
/// - The file group is **absent entirely** for anything that is not a regular
///   file. A directory's record simply ends after the common group, so the
///   record is variable-shaped and `returned.fileattr` is what says which
///   shape arrived.
private enum Field {
    /// An entry the kernel reported an error for carries only the returned
    /// attribute set and the error itself, so its record can be this short.
    static let errorOnly = 28
    static let error = 24
    static let name = 28
    static let deviceID = 36
    static let objectType = 40
    static let modified = 44
    static let flags = 60
    static let fileID = 64
    static let commonEnd = 72

    static let linkCount = 72
    static let logicalSize = 76
    static let allocatedSize = 84
    static let fileEnd = 92

    /// The extended pair, which follows whatever came before it: the file
    /// group for a file, the common group for anything else. Measured, like
    /// everything else here — see `AttributeLayoutTests`.
    static let cloneIDAfterFile = fileEnd
    static let cloneIDAfterCommon = commonEnd
}

/// One directory entry, pointing into the scanner's buffer rather than copying
/// out of it. Valid only until the next `getattrlistbulk` call, which is why
/// nothing here is `Sendable` and the name is raw bytes: turning a million
/// names into `String`s during a scan costs more than the scan.
struct DirectoryEntry {
    var name: UnsafeRawBufferPointer
    var deviceID: dev_t
    var objectType: UInt32
    var fileID: UInt64
    var flags: UInt32
    var modifiedSeconds: Int64
    var linkCount: UInt32
    /// Bytes of file data, ignoring how the filesystem stores it.
    var logicalSize: Int64
    /// Bytes of storage actually taken. Zero for a cloud placeholder, lower
    /// than logical for a compressed or sparse file, and the only figure that
    /// means anything when totalling disk space.
    var allocatedSize: Int64
    var hasModified: Bool
    var hasFileID: Bool
    var hasSizes: Bool
    /// The identity of the bytes rather than of the name. Two files duplicated
    /// in Finder share it until one of them is edited. Zero when the
    /// filesystem does not answer.
    var cloneID: UInt64

    var isDirectory: Bool { objectType == UInt32(VDIR.rawValue) }
    var isSymbolicLink: Bool { objectType == UInt32(VLNK.rawValue) }

    /// `SF_DATALESS` marks a file whose bytes live in iCloud. Its logical size
    /// is real and its allocated size is not, and reading it through the
    /// higher-level file APIs can start a download — so it is detected here,
    /// from metadata the scan already has, and never touched again.
    var isDataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
    var isHardLinked: Bool { linkCount > 1 }
}

enum AttributeReaderError: Error, Equatable {
    /// A filesystem answered with a different set of attributes than was asked
    /// for, so the fixed offsets above no longer describe the bytes. The
    /// caller re-reads that directory with the portable engine rather than
    /// parsing whatever this is.
    case unexpectedLayout(commonattr: UInt32)
    case truncatedRecord
}

/// Walks the records in one filled buffer.
struct AttributeReader {
    private let base: UnsafeRawPointer
    private let limit: Int
    private var cursor: Int = 0
    private var remaining: Int

    init(buffer: UnsafeRawPointer, byteCount: Int, entryCount: Int) {
        self.base = buffer
        self.limit = byteCount
        self.remaining = entryCount
    }

    /// `nil` once the buffer is exhausted. Entries the kernel reported an
    /// error for are skipped: an unreadable entry is not a missing one, and
    /// the caller records the directory as incompletely covered instead.
    mutating func next() throws -> DirectoryEntry? {
        while remaining > 0 {
            guard cursor + Field.errorOnly <= limit else { throw AttributeReaderError.truncatedRecord }
            let record = base + cursor
            let length = Int(record.loadUnaligned(as: UInt32.self))
            guard length >= Field.errorOnly, cursor + length <= limit else {
                throw AttributeReaderError.truncatedRecord
            }
            remaining -= 1
            cursor += length

            let returned = record.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            // Skipped, not fatal: one entry the kernel could not describe
            // leaves the rest of the directory perfectly readable, and
            // throwing here would mark the whole folder unreadable over it.
            if record.loadUnaligned(fromByteOffset: Field.error, as: UInt32.self) != 0 { continue }
            guard length >= Field.commonEnd else { throw AttributeReaderError.truncatedRecord }

            // Everything after this point is read at a constant offset, so a
            // filesystem that packed a different set has to be caught here.
            let wanted = AttributeRequest.common
            guard returned.commonattr & wanted == wanted else {
                throw AttributeReaderError.unexpectedLayout(commonattr: returned.commonattr)
            }

            let reference = record.loadUnaligned(fromByteOffset: Field.name, as: attrreference_t.self)
            let nameStart = Field.name + Int(reference.attr_dataoffset)
            // attr_length counts the terminator; the rest of DiskBop wants the
            // bytes without it.
            let nameLength = Int(reference.attr_length) - 1
            guard nameLength > 0, cursor - length + nameStart + nameLength <= limit else { continue }

            let modified = record.loadUnaligned(fromByteOffset: Field.modified, as: timespec.self)
            let hasModified = returned.commonattr & UInt32(ATTR_CMN_MODTIME) != 0 && modified.tv_sec != 0
            // The record has to be long enough to hold the group as well as
            // claim it, or the "sizes" would be read out of whatever follows —
            // which, for the last record in a buffer, is the name bytes.
            let hasSizes = returned.fileattr & AttributeRequest.file == AttributeRequest.file
                && length >= Field.allocatedSize + MemoryLayout<Int64>.size

            // The extended pair follows whatever came before it, so where it
            // is depends on whether the file group arrived. Absent on a
            // filesystem that does not answer, which is a `0` here and no
            // claim anywhere.
            let cloneStart = hasSizes ? Field.cloneIDAfterFile : Field.cloneIDAfterCommon
            let hasClone = returned.forkattr & AttributeRequest.fork == AttributeRequest.fork
                && length >= cloneStart + MemoryLayout<UInt64>.size

            return DirectoryEntry(
                name: UnsafeRawBufferPointer(start: record + nameStart, count: nameLength),
                deviceID: record.loadUnaligned(fromByteOffset: Field.deviceID, as: dev_t.self),
                objectType: record.loadUnaligned(fromByteOffset: Field.objectType, as: UInt32.self),
                fileID: record.loadUnaligned(fromByteOffset: Field.fileID, as: UInt64.self),
                flags: record.loadUnaligned(fromByteOffset: Field.flags, as: UInt32.self),
                modifiedSeconds: Int64(modified.tv_sec),
                linkCount: hasSizes
                    ? record.loadUnaligned(fromByteOffset: Field.linkCount, as: UInt32.self) : 1,
                logicalSize: hasSizes
                    ? record.loadUnaligned(fromByteOffset: Field.logicalSize, as: Int64.self) : 0,
                allocatedSize: hasSizes
                    ? record.loadUnaligned(fromByteOffset: Field.allocatedSize, as: Int64.self) : 0,
                hasModified: hasModified,
                hasFileID: returned.commonattr & UInt32(ATTR_CMN_FILEID) != 0,
                hasSizes: hasSizes,
                cloneID: hasClone
                    ? record.loadUnaligned(fromByteOffset: cloneStart, as: UInt64.self) : 0
            )
        }
        return nil
    }
}
