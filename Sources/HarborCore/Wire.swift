import Foundation

/// CLI ⇄ app protocol: one JSON object per line over a Unix socket.
/// The app (in the owner's login session) owns the Keychain and policy; the CLI runs the
/// command as whoever called it (the owner, a service account, …), so the app never runs
/// commands for callers.
public enum Wire {
    public static let directory = "/Users/Shared/CredentialHarbor"
    public static let socketPath = directory + "/harbor.sock"
    public static let cliPath = directory + "/bin/harbor"
    /// Written by the app that installed the CLI: its bundle path, so the CLI starts exactly that copy.
    public static let appPathFile = directory + "/bin/app-path"
    public static let keyVariable = "HARBOR_AGENT_KEY"
    /// Optional localhost TCP listener for containers (Docker Desktop: host.docker.internal:47821).
    public static let tcpPort: UInt16 = 47821
    /// What this broker supports, answered to "hello" before any Keychain access.
    public static let features = ["noninteractive", "script", "preflight"]

    public struct Request: Codable, Sendable {
        public var op: String // "hello" | "list" | "fetch" | "done" | "preflight" (1.7: checks a fetch, reads no secret)
        public var key = ""
        public var aliases: [String] = []
        public var command = ""
        public var cwd = ""
        public var exit: Int32?
        /// Background callers: fail instead of showing any unlock or access dialog.
        public var noninteractive: Bool?
        /// `harbor script`: the script's resolved path, checked against credentials locked to scripts. Older apps ignore it.
        public var script: String?
        public init(op: String, key: String = "", aliases: [String] = [], command: String = "", cwd: String = "", exit: Int32? = nil, noninteractive: Bool? = nil, script: String? = nil) {
            self.op = op; self.key = key; self.aliases = aliases; self.command = command; self.cwd = cwd; self.exit = exit; self.noninteractive = noninteractive; self.script = script
        }
    }

    public struct Credential: Codable, Sendable {
        public var alias: String
        public var username: String
        public var note: String
        public var secret: String?
        public init(alias: String, username: String, note: String, secret: String? = nil) {
            self.alias = alias; self.username = username; self.note = note; self.secret = secret
        }
    }

    public struct Response: Codable, Sendable {
        public var ok: Bool
        public var error: String?
        public var agent: String?
        public var credentials: [Credential] = []
        public var features: [String]?
        public init(ok: Bool, error: String? = nil, agent: String? = nil, credentials: [Credential] = [], features: [String]? = nil) {
            self.ok = ok; self.error = error; self.agent = agent; self.credentials = credentials; self.features = features
        }
        public static func deny(_ reason: String) -> Response { Response(ok: false, error: reason) }
    }

    /// Process ID on the other end of a connected Unix socket.
    /// "pid 123" for a known pid; "pid unknown" instead of the 0 a failed LOCAL_PEERPID gives (test6 F2).
    public static func describePID(_ pid: pid_t) -> String { pid > 0 ? "pid \(pid)" : "pid unknown" }

    public static func peerPID(_ fd: Int32) -> pid_t {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, 0 /* SOL_LOCAL */, 0x002 /* LOCAL_PEERPID */, &pid, &size) == 0 ? pid : 0
    }

    public static func connect() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = unixAddress(socketPath)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if result != 0 { let saved = errno; close(fd); errno = saved; return nil } // callers report errno
        return fd
    }

    /// Why connect() failed, in terms an agent (or its owner) can act on.
    public static func explain(_ code: Int32) -> String {
        let detail = "\(String(cString: strerror(code))), errno \(code)"
        switch code {
        case ENOENT: return "No socket at \(socketPath) (\(detail)). The Credential Harbor app isn't running, or this process can't see the Mac's /Users/Shared (container, VM or another machine)."
        case ECONNREFUSED: return "The socket exists but nothing is listening (\(detail)). The Credential Harbor app quit; reopen it."
        case EPERM, EACCES: return "Not allowed to connect to \(socketPath) (\(detail)). This process runs in a sandbox that blocks local sockets; allow it to reach that path, or run harbor outside the sandbox."
        default: return "Could not connect to \(socketPath) (\(detail))."
        }
    }

    public static func unixAddress(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let bytes = Array(path.utf8.prefix(buffer.count - 1))
            buffer.copyBytes(from: bytes)
        }
        return address
    }
}

/// Newline-delimited JSON over a file descriptor.
public final class LineChannel {
    private let fd: Int32
    private var buffer = Data()
    public init(_ fd: Int32) { self.fd = fd }

    public func send<T: Encodable>(_ value: T) throws {
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                guard written > 0 else { throw HarborError.usage("Connection to Credential Harbor lost.") }
                offset += written
            }
        }
    }

    /// nil on EOF.
    public func receive<T: Decodable>(_ type: T.Type) throws -> T? {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<newline]
                buffer = Data(buffer[buffer.index(after: newline)...])
                return try JSONDecoder().decode(T.self, from: line)
            }
            guard buffer.count < 1_000_000 else { throw HarborError.usage("Message too large.") }
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[..<count])
        }
    }
}
