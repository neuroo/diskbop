//
//  DiskWork.swift
//  DiskBop
//

import DiskBopCore

/// The long jobs reading one disk, so that losing the disk stops them.
///
/// A duplicates pass reading gigabytes, a read of dates out of file headers
/// and a copy off the disk all outlive the path they were started on, and
/// against a drive that has been pulled every one of them can only fail once
/// per file. One registry rather than a flag per job, because the question
/// `release` asks is "what was reading *this* disk": a fourth kind of long
/// job registers here or it is invisible to that question.
struct DiskWork {

    private var tokens: [VolumeIdentity: [ScanToken]] = [:]

    /// Notes that `token` is reading `identity` and hands it straight back.
    @discardableResult
    mutating func begin(_ token: ScanToken, on identity: VolumeIdentity) -> ScanToken {
        tokens[identity, default: []].append(token)
        return token
    }

    mutating func end(_ token: ScanToken, on identity: VolumeIdentity) {
        tokens[identity]?.removeAll { $0 === token }
        if tokens[identity]?.isEmpty == true { tokens[identity] = nil }
    }

    /// Stops everything that was reading this disk.
    mutating func stopEverything(on identity: VolumeIdentity) {
        for token in tokens[identity] ?? [] { token.cancel() }
        tokens[identity] = nil
    }

    func isWorking(on identity: VolumeIdentity) -> Bool {
        !(tokens[identity] ?? []).isEmpty
    }
}
