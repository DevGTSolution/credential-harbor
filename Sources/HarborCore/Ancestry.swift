import Foundation

/// Who is calling: the executable paths from the socket's peer process up through its parents, and how
/// the walk ended. Linked apps are recognised by these paths, so a walk that stops early can only fail to
/// recognise an app, never invent one.
///
/// 1.7: parents are read with PROC_PIDT_SHORTBSDINFO. The full PROC_PIDTBSDINFO record is refused (EPERM)
/// for a root-owned process such as the /usr/bin/login between a terminal app and its shell, so a call from
/// an ordinary Rex or Terminal shell stopped there and was reported as "No HARBOR_AGENT_KEY". The short
/// record carries the parent ID and is readable for those processes.
public enum Ancestry {
    /// Deepest chain followed. Callers sit a handful of levels below launchd.
    public static let limit = 32

    /// One parent lookup.
    public enum Step: Equatable, Sendable {
        case parent(pid_t)
        /// The process is gone (ESRCH): it exited while Harbor was looking.
        case exited
        /// Refused or incomplete: `bytes` is what the call returned (0 or a short read).
        case failed(errno: Int32, bytes: Int32)
    }

    /// Why a walk stopped before reaching launchd.
    public enum Failure: Equatable, Sendable {
        /// The connection has no local process (e.g. the TCP listener for containers).
        case noPeer
        case lookup(pid: pid_t, errno: Int32, bytes: Int32)
        case exited(pid: pid_t)
        case cycle(pid: pid_t)
        case limit(Int)

        /// For the caller and the activity log: process IDs and errno only, never arguments or environments.
        public var reason: String {
            switch self {
            case .noPeer: return "this connection has no local caller process to check"
            case let .lookup(pid, code, bytes):
                let error = code == 0 ? "no error code" : "\(String(cString: strerror(code))), errno \(code)"
                return bytes > 0 ? "the parent lookup for process \(pid) returned \(bytes) of \(Ancestry.shortInfoSize) bytes (\(error))"
                                 : "the parent lookup for process \(pid) failed (\(error))"
            case let .exited(pid): return "process \(pid) exited while Harbor was checking it"
            case let .cycle(pid): return "the process chain loops back to process \(pid)"
            case let .limit(depth): return "the process chain is deeper than \(depth) levels"
            }
        }
    }

    public struct Result: Equatable, Sendable {
        /// Executable paths, caller first.
        public var paths: [String]
        /// nil: the walk reached launchd (or the caller is launchd itself).
        public var failure: Failure?
        public init(paths: [String], failure: Failure?) { self.paths = paths; self.failure = failure }
    }

    /// Walks from `start` towards launchd. `path` and `parent` are the lookups; the live ones are below.
    /// Stops on a failed lookup, an exited process, a process seen twice, or after `limit` processes.
    public static func walk(from start: pid_t, limit: Int = limit, path: (pid_t) -> String?, parent: (pid_t) -> Step) -> Result {
        guard start > 0 else { return Result(paths: [], failure: .noPeer) }
        var paths: [String] = []
        var seen = Set<pid_t>()
        var pid = start
        for _ in 0..<max(limit, 0) {
            guard pid > 1 else { return Result(paths: paths, failure: nil) }
            guard seen.insert(pid).inserted else { return Result(paths: paths, failure: .cycle(pid: pid)) }
            if let executable = path(pid) { paths.append(executable) }
            switch parent(pid) {
            case let .parent(next): pid = next
            case .exited: return Result(paths: paths, failure: .exited(pid: pid))
            case let .failed(code, bytes): return Result(paths: paths, failure: .lookup(pid: pid, errno: code, bytes: bytes))
            }
        }
        return Result(paths: paths, failure: pid > 1 ? .limit(limit) : nil)
    }

    /// The live walk for a socket peer.
    public static func of(_ start: pid_t) -> Result { walk(from: start, path: executablePath, parent: parent) }

    public static let shortInfoSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)

    /// Executable path of a process, as the kernel reports it.
    public static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Parent of a process from its short BSD record. Only a complete record for this exact process counts.
    public static func parent(_ pid: pid_t) -> Step {
        var info = proc_bsdshortinfo()
        errno = 0
        let bytes = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, shortInfoSize)
        let code = errno
        guard bytes == shortInfoSize else { return code == ESRCH ? .exited : .failed(errno: code, bytes: bytes) }
        guard info.pbsi_pid == UInt32(pid) else { return .failed(errno: 0, bytes: bytes) }
        return .parent(pid_t(bitPattern: info.pbsi_ppid))
    }

    /// The pre-1.7 lookup (full BSD record), kept only so the checks can show the difference on this Mac.
    public static func legacyParent(_ pid: pid_t) -> Step {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        let code = errno
        guard bytes == size else { return code == ESRCH ? .exited : .failed(errno: code, bytes: bytes) }
        return .parent(pid_t(bitPattern: info.pbi_ppid))
    }
}

/// Which agent a request is for. An explicit key always decides (a wrong key is refused, never replaced by a
/// linked app); without one, the first agent with a link that contains a process in the chain.
public enum CallerMatch: Equatable, Sendable {
    case keyed(Int)
    case unknownKey
    case linked(Int)
    /// No key, no link matched, and the walk was complete: the caller really isn't linked.
    case unlinked(app: String?)
    /// No key, no link matched, and the walk stopped early: a linked app may sit above where it stopped.
    case lookupFailed(Ancestry.Failure, checked: Int, app: String?)

    /// `keyHashes[i]` and `links[i]` describe agent i. `hash` turns the presented key into a stored hash.
    public static func resolve(key: String, keyHashes: [String?], links: [[String]], lineage: Ancestry.Result, hash: (String) -> String) -> CallerMatch {
        if !key.isEmpty {
            let presented = hash(key)
            return keyHashes.firstIndex(of: presented).map { .keyed($0) } ?? .unknownKey
        }
        if let index = links.firstIndex(where: { agentLinks in agentLinks.contains { link in lineage.paths.contains { $0.hasPrefix(link + "/") } } }) {
            return .linked(index)
        }
        let app = lineage.paths.compactMap(appBundle).first
        guard let failure = lineage.failure else { return .unlinked(app: app) }
        return .lookupFailed(failure, checked: lineage.paths.count, app: app)
    }

    /// Outermost .app bundle containing an executable path, if any.
    public static func appBundle(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }
}

/// Credential grants and script locks for one request, without reading any secret.
public enum Permission {
    public enum Outcome: Equatable, Sendable {
        case allowed
        /// Not ticked for the agent, or no longer in the vault (revoked or deleted).
        case notAllowed(alias: String)
        /// Locked to scripts, and this call isn't an approved script.
        case lockedToScripts(alias: String, approved: [String])
        /// Approved script, but its contents changed since approval.
        case scriptChanged(alias: String, script: String)
    }

    /// `pins[alias]`: approved script path → SHA-256. `fileHash` reads the script; it is never run.
    public static func check(aliases: [String], allowed: Set<String>, inVault: Set<String>, pins: [String: [String: String]],
                             script: String?, fileHash: (String) -> String?) -> Outcome {
        if let missing = aliases.first(where: { !allowed.contains($0) || !inVault.contains($0) }) { return .notAllowed(alias: missing) }
        for alias in aliases {
            guard let locks = pins[alias], !locks.isEmpty else { continue }
            guard let script, let approvedHash = locks[script] else { return .lockedToScripts(alias: alias, approved: locks.keys.sorted()) }
            guard fileHash(script) == approvedHash else { return .scriptChanged(alias: alias, script: script) }
        }
        return .allowed
    }
}
