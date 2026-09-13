//
//  AgentLock.swift
//  DiskBopCore
//

import Foundation

/// Whether the background agent is running, asked of the kernel rather than
/// of a file the agent wrote.
///
/// The agent takes an exclusive `flock` on this file when it starts and holds
/// it for as long as it lives; anything else that tries to take it is refused
/// while it does. That makes liveness **exact and free**: the kernel drops the
/// lock when the process ends however it ends — cleanly, killed, or crashed —
/// so there is no window in which a dead agent still looks alive, and nothing
/// has to write anything on a clock to keep saying so.
///
/// A heartbeat was the obvious alternative and it is a poll: a file written
/// every minute, forever, on a Mac where nothing is happening, to answer a
/// question the kernel already knows the answer to.
///
/// The file itself is not the signal and is deliberately left behind. Removing
/// it on the way out would race anyone opening it, and an unlocked file already
/// answers "no agent" correctly.
public enum AgentLock {

    /// The agent's claim, held open for the lifetime of the process.
    ///
    /// Not optional, and not closed anywhere: releasing it early would tell
    /// the app it is free to start its own watchers while this process is
    /// still running them.
    public final class Claim {
        private let descriptor: Int32

        /// `nil` when another agent already holds the lock, which is the
        /// answer to "should this process be running at all".
        public init?(at url: URL) {
            let path = url.path(percentEncoded: false)
            let opened = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard opened >= 0 else { return nil }
            guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
                close(opened)
                return nil
            }
            descriptor = opened
        }

        deinit {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }

    /// Whether somebody is holding the lock right now.
    ///
    /// Asked by trying to take it and handing it straight back. `flock` is per
    /// open file description rather than per process, so this is a true answer
    /// even when the asker is the same process that holds it — which is what
    /// lets a test hold the lock and check what the app makes of it.
    public static func isHeld(at url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        // Deliberately no `O_CREAT`: a lock file that does not exist means no
        // agent has ever run here, and making one to find that out would leave
        // a file behind for nothing.
        let opened = open(path, O_RDONLY | O_CLOEXEC)
        guard opened >= 0 else { return false }
        defer { close(opened) }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else { return true }
        flock(opened, LOCK_UN)
        return false
    }
}
