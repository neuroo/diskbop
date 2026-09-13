//
//  FileKind.swift
//  DiskBopCore
//

/// The coarse groupings the Kind filter offers. Deliberately few: the point is
/// to let someone say "show me the videos", not to classify a filesystem.
///
/// Classification is by filename extension alone. It is a hint for filtering
/// and never a claim about what a file contains, so nothing in DiskBop treats
/// a kind as a reason to remove something.
public enum FileKind: UInt8, Sendable, CaseIterable, Codable {
    case other = 0
    case video = 1
    case document = 2
    case archive = 3
    case installer = 4
    case image = 5
    case audio = 6
    case developer = 7

    public var label: String {
        switch self {
        case .other: "Other"
        case .video: "Videos"
        case .document: "Documents"
        case .archive: "Archives"
        case .installer: "Installers"
        case .image: "Images"
        case .audio: "Audio"
        case .developer: "Developer files"
        }
    }

    /// SF Symbol for the row icon.
    public var symbolName: String {
        switch self {
        case .other: "doc"
        case .video: "film"
        case .document: "doc.text"
        case .archive: "archivebox"
        case .installer: "shippingbox"
        case .image: "photo"
        case .audio: "waveform"
        case .developer: "chevron.left.forwardslash.chevron.right"
        }
    }
}

public enum FileKindTable {

    private static let entries: [(FileKind, String)] = [
        (.video, "mov mp4 m4v avi mkv mpg mpeg wmv flv webm mts m2ts prores braw r3d"),
        (.audio, "mp3 m4a aac wav aiff aif flac alac ogg opus wma caf"),
        (.image, "jpg jpeg png gif heic heif tiff tif bmp webp raw cr2 cr3 nef arw dng orf rw2 psd ai svg"),
        (.document, "pdf doc docx pages rtf rtfd txt md key numbers xls xlsx ppt pptx epub odt csv"),
        (.archive, "zip tar gz tgz bz2 xz 7z rar sit sitx zst lz4 cpgz"),
        (.installer, "dmg pkg mpkg iso app ipa msi exe appx deb rpm"),
        (.developer, "o a dylib so xcarchive xcodeproj xcworkspace swiftmodule bc gcno gcda " +
            "dsym node whl egg jar class pyc framework"),
    ]

    /// Extensions of eight bytes or fewer, packed into a `UInt64` so a scan can
    /// classify a file without building a `String` for its name. That is worth
    /// the trouble: at a million files, one small allocation per entry costs
    /// more than reading the directories did.
    private static let packed: [UInt64: FileKind] = {
        var table: [UInt64: FileKind] = [:]
        for (kind, list) in entries {
            for name in list.split(separator: " ") where name.utf8.count <= 8 {
                table[pack(Array(name.utf8))] = kind
            }
        }
        return table
    }()

    /// The long tail. Only reached for an extension of nine bytes or more,
    /// which in practice means a package directory, not a file.
    private static let spelled: [String: FileKind] = {
        var table: [String: FileKind] = [:]
        for (kind, list) in entries {
            for name in list.split(separator: " ") where name.utf8.count > 8 {
                table[String(name)] = kind
            }
        }
        return table
    }()

    /// Directories macOS presents as a single item. Their contents are counted
    /// — a 4 GB app is 4 GB — but they are offered for review as one thing,
    /// because inviting someone to delete the database inside a photo library
    /// is how you destroy a photo library.
    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "appex", "xpc", "prefpane", "qlgenerator",
        "photoslibrary", "aplibrary", "musiclibrary", "tvlibrary", "logicx", "band", "fcpbundle",
        "rtfd", "pages", "numbers", "key", "sparsebundle", "sparseimage", "scptd", "download",
        "xcodeproj", "xcworkspace", "xcarchive", "playground", "dsym", "imovielibrary", "theater",
    ]

    private static let packedPackages: Set<UInt64> = Set(
        packageExtensions.filter { $0.utf8.count <= 8 }.map { pack(Array($0.utf8)) }
    )

    private static func pack(_ bytes: [UInt8]) -> UInt64 {
        var key: UInt64 = 0
        for (index, byte) in bytes.enumerated() {
            key |= UInt64(lowercasedASCII(byte)) << (index * 8)
        }
        return key
    }

    private static func lowercasedASCII(_ byte: UInt8) -> UInt8 {
        // Only ASCII is folded. A non-ASCII extension matches nothing in the
        // table, which is the right answer rather than a wrong one.
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }

    /// Start of the extension within `name`, or `nil` when there is none. A
    /// leading dot does not begin one: `.gitignore` is a file called
    /// `.gitignore`, not an object of kind `gitignore`.
    private static func extensionStart(in name: UnsafeRawBufferPointer) -> Int? {
        var index = name.count - 1
        while index > 0 {
            if name[index] == UInt8(ascii: ".") { return index + 1 }
            index -= 1
        }
        return nil
    }

    public static func kind(forUTF8 name: UnsafeRawBufferPointer) -> FileKind {
        guard let start = extensionStart(in: name), start < name.count else { return .other }
        let length = name.count - start
        if length <= 8 {
            var key: UInt64 = 0
            for offset in 0..<length {
                key |= UInt64(lowercasedASCII(name[start + offset])) << (offset * 8)
            }
            return packed[key] ?? .other
        }
        guard length <= 32 else { return .other }
        return spelled[lowercasedExtension(name, from: start)] ?? .other
    }

    public static func isPackage(directoryUTF8 name: UnsafeRawBufferPointer) -> Bool {
        guard let start = extensionStart(in: name), start < name.count else { return false }
        let length = name.count - start
        if length <= 8 {
            var key: UInt64 = 0
            for offset in 0..<length {
                key |= UInt64(lowercasedASCII(name[start + offset])) << (offset * 8)
            }
            return packedPackages.contains(key)
        }
        guard length <= 32 else { return false }
        return packageExtensions.contains(lowercasedExtension(name, from: start))
    }

    private static func lowercasedExtension(_ name: UnsafeRawBufferPointer, from start: Int) -> String {
        var scalars = ""
        scalars.reserveCapacity(name.count - start)
        for offset in start..<name.count {
            scalars.append(Character(UnicodeScalar(lowercasedASCII(name[offset]))))
        }
        return scalars
    }

    // MARK: - Name-based entry points, for the parts of the app that hold a String

    public static func kind(forName name: String) -> FileKind {
        var name = name
        return name.withUTF8 { kind(forUTF8: UnsafeRawBufferPointer($0)) }
    }

    public static func isPackage(directoryName name: String) -> Bool {
        var name = name
        return name.withUTF8 { isPackage(directoryUTF8: UnsafeRawBufferPointer($0)) }
    }
}
