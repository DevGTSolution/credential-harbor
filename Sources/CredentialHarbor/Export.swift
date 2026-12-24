import Foundation
import HarborCore
import Network

enum ExportKind: String, Codable, CaseIterable, Identifiable {
    case off = "Off", loki = "Loki", webhook = "Webhook (JSON)", syslog = "Syslog (UDP)"
    var id: String { rawValue }
}

/// Sends finished events to the log server set in Settings → Log export. Loki and webhook events go through a
/// disk outbox (one JSON event per line), so nothing is lost while the server is down; they are retried every
/// 30 s. Syslog is UDP: sent once, never queued. Events never contain secrets, only `{{AI-X}}` names.
final class Exporter: @unchecked Sendable {
    static let shared = Exporter()
    /// Latest result, for the Settings card. Called on the export queue.
    var onStatus: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "harbor.export", qos: .utility)
    private let outbox = Store.folder.appendingPathComponent("export-outbox.jsonl")
    private let maxOutbox = 20_000_000
    private var timer: DispatchSourceTimer?
    private let host: String = {
        var name = [CChar](repeating: 0, count: 256)
        return gethostname(&name, name.count) == 0 ? String(cString: name) : "unknown"
    }()

    private init() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in self?.sendPending(Store.shared.settings()) }
        timer.resume()
        self.timer = timer
    }

    func enqueue(_ event: Event, settings: Settings) {
        guard settings.exportKind != .off, !settings.exportTarget.isEmpty, let line = line(for: event) else { return }
        queue.async {
            if settings.exportKind == .syslog { self.sendSyslog(line, event: event, target: settings.exportTarget); return }
            self.append(line)
            self.sendPending(settings)
        }
    }

    func sendTest(_ settings: Settings) {
        enqueue(Event(agent: "Credential Harbor", user: NSUserName(), aliases: [], command: "test event from Settings", cwd: "", result: "test", ok: true), settings: settings)
    }

    /// On quit: let queued appends finish. Anything unsent stays in the outbox for next launch.
    func flush() { queue.sync {} }

    // MARK: On the export queue

    private func line(for event: Event) -> String? {
        guard let data = try? JSONEncoder.compact.encode(event),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        object["host"] = host
        object["app"] = "credential-harbor"
        guard let out = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: out, as: UTF8.self)
    }

    private func append(_ line: String) {
        let size = (try? FileManager.default.attributesOfItem(atPath: outbox.path)[.size] as? Int) ?? 0
        if size > maxOutbox {
            try? FileManager.default.removeItem(at: outbox)
            onStatus?("The export outbox passed 20 MB while the server was unreachable, so the oldest queued events were dropped. activity.json still has them.")
        }
        if !FileManager.default.fileExists(atPath: outbox.path) {
            FileManager.default.createFile(atPath: outbox.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: outbox) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    private func sendPending(_ settings: Settings) {
        guard settings.exportKind == .loki || settings.exportKind == .webhook,
              let url = URL(string: settings.exportTarget), url.scheme == "https" || url.scheme == "http",
              let text = try? String(contentsOf: outbox, encoding: .utf8) else { return }
        var lines = text.split(separator: "\n").map(String.init)
        var sent = 0
        while !lines.isEmpty {
            let batch = Array(lines.prefix(500))
            let body: Data? = settings.exportKind == .loki ? lokiBody(batch) : Data(("[" + batch.joined(separator: ",") + "]").utf8)
            guard let body else { break }
            if let error = post(body, to: url, credential: settings.exportCredential) {
                onStatus?("Couldn't send to \(url.host() ?? settings.exportTarget): \(ActivityText.sentence("\(error)")) \(lines.count) event\(lines.count == 1 ? "" : "s") waiting; retrying every 30 s.")
                break
            }
            lines.removeFirst(batch.count)
            sent += batch.count
        }
        guard sent > 0 else { return }
        try? Data(lines.map { $0 + "\n" }.joined().utf8).write(to: outbox, options: .atomic)
        chmod(outbox.path, 0o600)
        if lines.isEmpty { onStatus?("Sent \(sent) event\(sent == 1 ? "" : "s") to \(url.host() ?? settings.exportTarget) at \(Date().formatted(date: .omitted, time: .standard)).") }
    }

    /// Loki push API: one stream labelled app + host; each value is [nanoseconds, JSON line].
    private func lokiBody(_ lines: [String]) -> Data? {
        let values: [[String]] = lines.map { line in
            let date = (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["date"] as? String
            let time = date.flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
            return [String(Int64(time.timeIntervalSince1970 * 1_000_000_000)), line]
        }
        let push: [String: Any] = ["streams": [["stream": ["app": "credential-harbor", "host": host], "values": values]]]
        return try? JSONSerialization.data(withJSONObject: push)
    }

    /// nil on a 2xx answer, otherwise a short reason.
    private func post(_ body: Data, to url: URL, credential: String) -> String? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !credential.isEmpty {
            guard let secret = try? Vault.secret(credential, interactive: false) else { return "can't read \(credential) (approved in Harbor?)" }
            let user = (try? Vault.username(credential)) ?? ""
            request.setValue(user.isEmpty ? "Bearer \(secret)" : "Basic \(Data("\(user):\(secret)".utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: String?
        URLSession.shared.dataTask(with: request) { _, response, error in
            if let error { failure = error.localizedDescription }
            else if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) { failure = "HTTP \(status)" }
            done.signal()
        }.resume()
        done.wait()
        return failure
    }

    /// RFC 5424 over UDP to host:port (default port 514).
    private func sendSyslog(_ line: String, event: Event, target: String) {
        let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
        guard let name = parts.first, !name.isEmpty, let port = NWEndpoint.Port(parts.count > 1 ? parts[1] : "514") else {
            onStatus?("Syslog target must be host or host:port."); return
        }
        let severity = event.ok == true ? 6 : 4   // info, or warning for denied and failed calls
        let message = "<\(8 + severity)>1 \(ISO8601DateFormatter().string(from: event.date)) \(host) CredentialHarbor - activity - \(line)"
        let connection = NWConnection(host: NWEndpoint.Host(name), port: port, using: .udp)
        connection.start(queue: queue)
        connection.send(content: Data(message.utf8), completion: .contentProcessed { [weak self] error in
            self?.onStatus?(error.map { "Syslog send failed: \(ActivityText.sentence($0.localizedDescription))" } ?? "Sent to syslog \(name):\(port) at \(Date().formatted(date: .omitted, time: .standard)).")
            connection.cancel()
        })
    }
}
