import Foundation

/// 1.7: wording shared by the Activity page, its export and the broker, kept here so HarborChecks can test it.
public enum ActivityText {
    /// What Activity, the export and the log server receive. Said the same way in each place.
    public static let audited = "Every harbor call that reaches the app: run, ssh, script, list, check and doctor, allowed or denied. Never secrets."

    /// Result line for a `list` request. `requested` holds the names `harbor check` asked about (empty for list/doctor).
    public static func listResult(requested: [String], allowed: Set<String>, count: Int) -> (result: String, ok: Bool) {
        if requested.isEmpty { return ("listed \(count) credential name\(count == 1 ? "" : "s"), nothing fetched", true) }
        let yes = requested.filter(allowed.contains)
        let no = requested.filter { !allowed.contains($0) }
        let tail = no.isEmpty ? "" : "; not allowed: \(no.joined(separator: ", "))"
        return ("checked \(yes.count) of \(requested.count) allowed, nothing fetched\(tail)", no.isEmpty)
    }

    /// Ends a message with exactly one period, so "…the server." + "." can't print "server..".
    public static func sentence(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix(".") { t.removeLast() }
        return t + "."
    }

    /// A name not yet in `existing`: "New agent", then "New agent 2", "New agent 3" …
    public static func uniqueName(_ base: String, existing: [String]) -> String {
        guard existing.contains(base) else { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}

/// 1.7: what an Activity export will hold, shown before the save panel opens.
public struct ExportScope: Equatable {
    public let agent: String?   // nil: every agent
    public let count: Int
    public let total: Int

    public init(agent: String?, count: Int, total: Int) { self.agent = agent; self.count = count; self.total = total }

    public var label: String { agent.map { "\(count) event\(count == 1 ? "" : "s") for \($0)" } ?? "all \(total) event\(total == 1 ? "" : "s")" }
    public var fileName: String {
        guard let agent else { return "harbor-activity-all.json" }
        let safe = agent.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
        return "harbor-activity-\(String(safe).lowercased()).json"
    }
    public var message: String { "Exports \(label) (newest last), as JSON. Holds agent, credential names, command, result, user and time; never secrets." }
}
