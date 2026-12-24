import Foundation

/// How an agent reaches harbor, in the words the Agents list and page show (test6 F5). A key and a linked app are
/// two ways in; an agent with a linked app (e.g. Terminal.app) needs no key.
public struct AgentAccess: Equatable {
    public enum Tone: Equatable { case good, muted, danger }
    public let status: String     // Agents list badge
    public let tone: Tone
    public let keyLine: String    // Agent key card

    public init(hasKey: Bool, keyCreated: String?, links: [String], allowed: Int, paused: Bool) {
        let count = "\(allowed) credential\(allowed == 1 ? "" : "s")"
        let via = links.first.map { URL(fileURLWithPath: $0).lastPathComponent + (links.count > 1 ? " + \(links.count - 1) more" : "") }
        if paused { status = "Paused"; tone = .danger }
        else if hasKey { status = count; tone = .good }
        else if let via { status = "Linked via \(via) · \(count)"; tone = .good }
        else { status = "No key or linked app"; tone = .muted }
        if hasKey { keyLine = keyCreated.map { "Key created \($0)" } ?? "Key set" }
        else if let via { keyLine = "No key. Optional: harbor calls launched from \(via) already count as this agent. Add a key only for tools started outside it." }
        else { keyLine = "No key yet, and no linked app. Generate a key, or link the app it runs in, so this agent can use harbor." }
    }
}
