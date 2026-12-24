import Foundation

/// `harbor run [--env NAME=VALUE]... [--askpass AI-X] [--stdin AI-X] [--] command args...`
/// `{{AI-X}}` in VALUE or args becomes the password, `{{AI-X.user}}` the username.
public struct RunSpec: Equatable, Sendable {
    public var env: [String: String] = [:]
    public var askpass: String?
    public var stdin: String?
    public var command: [String] = []
    /// Background callers: never prompt; fail with exit 64/77/69 instead.
    public var noninteractive = false

    public init(env: [String: String] = [:], askpass: String? = nil, stdin: String? = nil, command: [String] = []) {
        self.env = env; self.askpass = askpass; self.stdin = stdin; self.command = command
    }

    /// Every alias the command needs, so they can be fetched (and audited) up front.
    public var aliases: Set<String> {
        var names = Set([askpass, stdin].compactMap { $0 })
        for text in command + env.values { names.formUnion(Template.references(in: text).map(\.alias)) }
        return names
    }

    public static func parse(_ args: [String]) throws -> RunSpec {
        var spec = RunSpec()
        var index = 0
        func value(_ flag: String) throws -> String {
            index += 1
            guard index < args.count else { throw HarborError.usage("\(flag) needs a value") }
            return args[index]
        }
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--env":
                let pair = try value(arg)
                guard let eq = pair.firstIndex(of: "="), eq != pair.startIndex else { throw HarborError.usage("--env expects NAME=VALUE, got \(pair)") }
                spec.env[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
            case "--askpass": spec.askpass = try value(arg)
            case "--stdin": spec.stdin = try value(arg)
            case "--noninteractive": spec.noninteractive = true
            case "--": spec.command = Array(args[(index + 1)...]); index = args.count
            default:
                guard !arg.hasPrefix("--") else { throw HarborError.usage("Unknown option \(arg)") }
                spec.command = Array(args[index...]); index = args.count
            }
            index += 1
        }
        guard !spec.command.isEmpty else { throw HarborError.usage("No command given. Example: harbor run --askpass AI-Server -- ssh admin@server.local uptime") }
        for alias in spec.aliases where !Vault.isValidAlias(alias) { throw HarborError.invalidAlias(alias) }
        return spec
    }
}

public enum Template {
    public struct Reference: Hashable { public let token: String; public let alias: String; public let user: Bool }
    private static let pattern = try! NSRegularExpression(pattern: #"\{\{(AI-[A-Za-z0-9_-]+)(\.user)?\}\}"#)

    public static func references(in text: String) -> [Reference] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            Reference(token: String(text[Range(match.range, in: text)!]),
                      alias: String(text[Range(match.range(at: 1), in: text)!]),
                      user: match.range(at: 2).location != NSNotFound)
        }
    }

    public static func expand(_ text: String, secrets: [String: String], usernames: [String: String]) -> String {
        references(in: text).reduce(text) { result, ref in
            result.replacingOccurrences(of: ref.token, with: (ref.user ? usernames : secrets)[ref.alias] ?? "")
        }
    }
}

/// Replaces each secret in a stream of output with its name, before anyone sees it: as it is, line by line (a key
/// file's lines), and in base64, hex, URL-encoded and JSON-escaped form. It works on bytes, so binary output passes
/// through unchanged, and it holds back only output that could still turn out to be the start of a secret.
/// It stops accidents. A command that transforms a secret some other way (rev, gzip, a hash) isn't caught.
/// Clients/harbor-container has the same code in Python: change both.
public struct Redactor {
    private struct Pattern {
        let bytes: [UInt8]
        let mask: String
        let wraps: Bool   // base64 and hex tools break long lines
    }
    private enum Found { case none, partial, end(Int) }

    private var patterns: [[Pattern]] = Array(repeating: [], count: 256)  // by first byte, longest first
    private var held: [UInt8] = []

    public init(secrets: [String: String]) {
        var seen = Set<[UInt8]>(), all: [Pattern] = []
        for (alias, secret) in secrets.sorted(by: { $0.key < $1.key }) {
            for (bytes, wraps) in Self.forms(of: secret) where !bytes.isEmpty && seen.insert(bytes).inserted {
                all.append(Pattern(bytes: bytes, mask: "{{\(alias)}}", wraps: wraps))
            }
        }
        for pattern in all.sorted(by: { $0.bytes.count > $1.bytes.count }) { patterns[Int(pattern.bytes[0])].append(pattern) }
    }

    public static func redact(_ text: String, secrets: [String: String]) -> String {
        var redactor = Redactor(secrets: secrets)
        return String(decoding: redactor.feed(Data(text.utf8)) + redactor.finish(), as: UTF8.self)
    }

    public mutating func feed(_ data: Data) -> Data { held.append(contentsOf: data); return scan(atEnd: false) }
    public mutating func finish() -> Data { scan(atEnd: true) }

    private mutating func scan(atEnd: Bool) -> Data {
        var out = Data(), i = 0
        scanning: while i < held.count {
            guard case let candidates = patterns[Int(held[i])], !candidates.isEmpty else { out.append(held[i]); i += 1; continue }
            var end = 0, masks: [String] = []
            matching: for pattern in candidates {
                switch match(pattern, at: i) {
                case .none: continue
                case .partial: if !atEnd { break scanning }   // a longer secret may still be arriving
                case .end(let e): end = e; masks = [pattern.mask]; break matching
                }
            }
            guard end > 0 else { out.append(held[i]); i += 1; continue }
            // Another secret may start inside this one and run past its end.
            var j = i + 1
            while j < end {
                for pattern in patterns[Int(held[j])] {
                    switch match(pattern, at: j) {
                    case .none: continue
                    case .partial: if !atEnd { break scanning }
                    case .end(let e): if e > end { end = e; if masks.last != pattern.mask { masks.append(pattern.mask) } }
                    }
                }
                j += 1
            }
            out.append(contentsOf: masks.joined().utf8)
            i = end
        }
        held.removeFirst(i)
        return out
    }

    /// Terminals turn "\n" into "\r\n", so a "\r" the secret doesn't have is skipped.
    private func match(_ pattern: Pattern, at start: Int) -> Found {
        var i = start
        for byte in pattern.bytes {
            var skipped = 0
            while i < held.count, held[i] != byte, skipped < 2, held[i] == 0x0D || (pattern.wraps && held[i] == 0x0A) { i += 1; skipped += 1 }
            guard i < held.count else { return .partial }
            guard held[i] == byte else { return .none }
            i += 1
        }
        return .end(i)
    }

    private static func forms(of secret: String) -> [(bytes: [UInt8], wraps: Bool)] {
        let value = secret.trimmingCharacters(in: .newlines), plain = value.replacingOccurrences(of: "\r\n", with: "\n")
        var forms: [([UInt8], Bool)] = [(Array(plain.utf8), false)]
        let lines = plain.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.count > 1 { forms += lines.filter { $0.utf8.count >= 8 }.map { (Array($0.utf8), false) } }
        // ponytail: under 4 bytes an encoded form is 2-5 characters and would mask ordinary output, so only the plain form is.
        guard value.utf8.count >= 4 else { return forms }
        for text in Set([value, plain]) {
            let bytes = Array(text.utf8)
            for base64 in base64Forms(bytes) {
                forms.append((Array(base64.utf8), true))
                forms.append((Array(base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").utf8), true))
            }
            forms.append((Array(bytes.map { String(format: "%02x", $0) }.joined().utf8), true))
            forms.append((Array(bytes.map { String(format: "%02X", $0) }.joined().utf8), true))
            for safe in ["-._~", "-._~/", "-._~!'()*"] { for plus in [false, true] { for upper in [false, true] {
                forms.append((Array(percentEncoded(bytes, safe: Set(safe.utf8), plus: plus, upper: upper).utf8), false))
            } } }
            for slash in [false, true] { for ascii in [false, true] { for html in [false, true] { for upper in [false, true] {
                forms.append((Array(jsonEscaped(text, slash: slash, ascii: ascii, html: html, upper: upper).utf8), false))
            } } } }
        }
        return forms
    }

    /// The whole value, then the part that stays the same when the value sits inside something longer,
    /// e.g. "user:secret" in a Basic auth header: it starts at one of three positions in a base64 group.
    private static func base64Forms(_ bytes: [UInt8]) -> [String] {
        let whole = Data(bytes).base64EncodedString()
        return [whole] + (0..<3).map { shift in
            let text = Data([UInt8](repeating: 0, count: shift) + bytes).base64EncodedString()
            return String(text.prefix((shift + bytes.count) * 8 / 6).dropFirst([0, 2, 3][shift]))
        }
    }

    private static func percentEncoded(_ bytes: [UInt8], safe: Set<UInt8>, plus: Bool, upper: Bool) -> String {
        bytes.map { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return String(UnicodeScalar(byte))
            case 0x20 where plus: return "+"
            default: return safe.contains(byte) ? String(UnicodeScalar(byte)) : String(format: upper ? "%%%02X" : "%%%02x", byte)
            }
        }.joined()
    }

    private static func jsonEscaped(_ text: String, slash: Bool, ascii: Bool, html: Bool, upper: Bool) -> String {
        text.unicodeScalars.map { scalar in
            func code() -> String { String(scalar).utf16.map { String(format: upper ? "\\u%04X" : "\\u%04x", $0) }.joined() }
            switch scalar {
            case "\"": return "\\\""
            case "\\": return "\\\\"
            case "\n": return "\\n"
            case "\r": return "\\r"
            case "\t": return "\\t"
            case "\u{8}": return "\\b"
            case "\u{c}": return "\\f"
            case "/": return slash ? "\\/" : "/"
            case "<", ">", "&": return html ? code() : String(scalar)
            default: return scalar.value < 0x20 || (ascii && scalar.value > 0x7E) ? code() : String(scalar)
            }
        }.joined()
    }
}

public enum Runner {
    public static let askpassVariable = "HARBOR_ASKPASS_SECRET"

    /// Runs the command with secrets injected; every output chunk is redacted before `output` sees it.
    public static func execute(_ spec: RunSpec, secrets: [String: String], usernames: [String: String],
                               askpassExecutable: String, timeout: TimeInterval? = nil,
                               output: @escaping @Sendable (Data, _ isError: Bool) -> Void) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = spec.command.map { Template.expand($0, secrets: secrets, usernames: usernames) }
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: Wire.keyVariable) // the child doesn't need the agent key
        for (name, value) in spec.env { environment[name] = Template.expand(value, secrets: secrets, usernames: usernames) }
        if let alias = spec.askpass {
            // ponytail: secret rides in the child's env (same exposure as --env); a one-shot socket would avoid that.
            environment[askpassVariable] = secrets[alias]
            environment["SSH_ASKPASS"] = askpassExecutable
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["SUDO_ASKPASS"] = askpassExecutable
        }
        process.environment = environment

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input = spec.stdin.map { _ in Pipe() }
        if let input { process.standardInput = input }
        try process.run()
        if let input, let alias = spec.stdin {
            input.fileHandleForWriting.write(Data(((secrets[alias] ?? "") + "\n").utf8))
            try? input.fileHandleForWriting.close()
        }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } } }
        let group = DispatchGroup()
        pump(out, secrets: secrets, group: group) { output($0, false) }
        pump(err, secrets: secrets, group: group) { output($0, true) }
        process.waitUntilExit()
        group.wait()
        return process.terminationStatus
    }

    private static func pump(_ pipe: Pipe, secrets: [String: String], group: DispatchGroup, emit: @escaping @Sendable (Data) -> Void) {
        DispatchQueue.global().async(group: group) {
            let reader = pipe.fileHandleForReading
            var redactor = Redactor(secrets: secrets)
            func pass(_ data: Data) { if !data.isEmpty { emit(data) } }
            while case let chunk = reader.availableData, !chunk.isEmpty { pass(redactor.feed(chunk)) }
            pass(redactor.finish())
        }
    }
}
