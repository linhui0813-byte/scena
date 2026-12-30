import Darwin
import Foundation
import os

/// Process-wide lock-protected registry of active child process groups spawned by plugins or background jobs.
/// Ensures `applicationWillTerminate` reaps every child group cleanly with zero orphan processes.
public enum ChildProcessRegistry {
    private static let activePGIDs = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [])

    public static func register(pgid: pid_t) {
        let hostPID = getpid()
        let hostPGID = getpgrp()
        guard pgid > 0, pgid != hostPID, pgid != hostPGID else { return }
        activePGIDs.withLock { _ = $0.insert(pgid) }
    }

    public static func unregister(pgid: pid_t) {
        activePGIDs.withLock { _ = $0.remove(pgid) }
    }

    public static var activeCount: Int {
        activePGIDs.withLock { $0.count }
    }

    public static func terminateAll() {
        let snapshot = activePGIDs.withLock { set -> [pid_t] in
            let list = Array(set)
            set.removeAll()
            return list
        }
        let hostPID = getpid()
        let hostPGID = getpgrp()
        var toKill: [pid_t] = []
        for pgid in snapshot where pgid > 0 && pgid != hostPID && pgid != hostPGID {
            if getpgid(pgid) == pgid {
                _ = kill(-pgid, SIGTERM)
                toKill.append(pgid)
            }
        }
        guard !toKill.isEmpty else { return }
        usleep(100_000)
        for pgid in toKill where getpgid(pgid) == pgid {
            _ = kill(-pgid, SIGKILL)
        }
    }
}
