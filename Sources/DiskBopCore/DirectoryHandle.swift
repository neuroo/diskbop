//
//  DirectoryHandle.swift
//  DiskBopCore
//

import Darwin

/// An open directory, closed when the last reference to it goes.
///
/// Subdirectories are opened with `openat` relative to their parent rather
/// than by full path, which is why this is a class: a pending directory holds
/// a reference to its parent's handle, so ARC keeps exactly the descriptors
/// that are still needed open and closes each one the moment it is not. A
/// depth-first frontier therefore holds about one descriptor per level of the
/// tree, not one per pending directory.
///
/// The saving is real work avoided: resolving `/Volumes/Studio/a/b/c/d` makes
/// the kernel walk five components every time, where `openat` from `c` walks
/// one, and nothing has to build the path string in the first place.
/// An `errno` on its way back to a caller.
struct POSIXFailure: Error, Equatable, Sendable {
    let code: Int32
}

final class DirectoryHandle: @unchecked Sendable {
    let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    private static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// `errno` on failure. A folder DiskBop was not granted is an ordinary
    /// outcome, reported as incomplete coverage, never a crash.
    static func open(path: String) -> Result<DirectoryHandle, POSIXFailure> {
        let descriptor = Darwin.open(path, openFlags)
        guard descriptor >= 0 else { return .failure(POSIXFailure(code: errno)) }
        return .success(DirectoryHandle(descriptor: descriptor))
    }

    static func open(
        name: ContiguousArray<CChar>,
        in parent: DirectoryHandle
    ) -> Result<DirectoryHandle, POSIXFailure> {
        let descriptor = name.withUnsafeBufferPointer { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return -1 }
            return openat(parent.descriptor, base, openFlags)
        }
        guard descriptor >= 0 else { return .failure(POSIXFailure(code: errno)) }
        return .success(DirectoryHandle(descriptor: descriptor))
    }

    /// Called only when a directory named exactly Data is seen in a
    /// startup-disk walk. The mount point's listed ID differs from the ID
    /// obtained after opening it, so compare the parent directory instead.
    var isSystemVolumes: Bool {
        var parent = stat()
        var volumes = stat()
        return fstat(descriptor, &parent) == 0 && lstat("/System/Volumes", &volumes) == 0
            && parent.st_dev == volumes.st_dev && parent.st_ino == volumes.st_ino
    }

    /// The device this directory lives on, so the scan can stop at a mount
    /// point instead of wandering into another volume and counting it here.
    var deviceID: Int32? {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        return info.st_dev
    }
}
