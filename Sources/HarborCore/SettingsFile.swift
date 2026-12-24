import CryptoKit
import Foundation
import IOKit

/// Harbor settings in a file the owner can carry to another Mac (e.g. through iCloud Drive).
/// Holds no secrets and no agent keys: each Mac approves its own credentials and makes its own
/// keys. Credential health-check commands are left out because Harbor runs them with the secret.
public struct SettingsFile: Codable, Equatable {
    public struct Agent: Codable, Equatable {
        public var name: String
        public var kind: String
        public var allowed: [String]
        public var paused: Bool
        public var links: [String]
        /// 1.7: linked apps restored from another Mac and not yet turned on here. Optional, so 1.5/1.6 files read.
        public var pendingLinks: [String]?
        public init(name: String, kind: String, allowed: [String], paused: Bool, links: [String], pendingLinks: [String]? = nil) {
            self.name = name; self.kind = kind; self.allowed = allowed; self.paused = paused; self.links = links
            self.pendingLinks = pendingLinks?.isEmpty == true ? nil : pendingLinks
        }
    }

    /// 1.7: Settings → Log export. The credential is a name only; its secret stays in the Keychain.
    public struct LogExport: Codable, Equatable {
        public var kind: String
        public var target: String
        public var credential: String
        public init(kind: String, target: String, credential: String) { self.kind = kind; self.target = target; self.credential = credential }
    }

    public struct Options: Codable, Equatable {
        public var pauseAll: Bool
        public var notify: String
        public var retentionDays: Int
        public var theme: String
        public var containers: Bool
        public init(pauseAll: Bool, notify: String, retentionDays: Int, theme: String, containers: Bool) {
            self.pauseAll = pauseAll; self.notify = notify; self.retentionDays = retentionDays; self.theme = theme; self.containers = containers
        }
    }

    public static let format = "credential-harbor-settings"
    public var format = SettingsFile.format
    public var version = 1
    public var agents: [Agent]
    public var notes: [String: String]
    public var options: Options
    /// nil in files from 1.5/1.6: importing one leaves this Mac's log export as it is.
    public var logExport: LogExport?
    /// 1.7: which Mac wrote this backup, because two Macs can have the same name. Set only in backups.
    public var macID: String?

    public init(agents: [Agent], notes: [String: String], options: Options, logExport: LogExport? = nil) {
        self.agents = agents; self.notes = notes; self.options = options; self.logExport = logExport
    }

    /// Automatic backups: iCloud Drive's Credential Harbor/Backups, one file per Mac.
    public static var backupFolder: URL? { iCloudFolder?.appendingPathComponent("Backups") }

    /// "Demo's Mac mini" → "Demo's Mac mini.json"; characters a file name can't hold become "-".
    public static func backupName(forMac name: String) -> String {
        let cleaned = name.map { "/:\\".contains($0) || $0.isNewline ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return (cleaned.isEmpty ? "This Mac" : cleaned) + ".json"
    }

    /// The same for the life of the Mac, and different on every Mac even if they were set up from one image.
    /// A hash, so the hardware ID itself isn't in the file.
    public static let thisMacID: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let uuid = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        return SHA256.hash(data: Data("credential-harbor \(uuid ?? Host.current().localizedName ?? "")".utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }()

    /// This Mac's own backup in `folder`: "Name.json", or "Name (1a2b3c).json" when another Mac with the same name
    /// has that one. A file is only ever this Mac's if it says so, or (test builds before 178 didn't write an ID)
    /// if it holds exactly these settings, so no Mac overwrites another's backup.
    public func ownBackup(in folder: URL, mac: String, id: String) -> URL {
        let plain = Self.backupName(forMac: mac)
        let urls = [plain, "\(plain.dropLast(5)) (\(id.prefix(6))).json"].map { folder.appendingPathComponent($0) }
        return urls.first { isOwn($0, id: id) } ?? urls.first { !FileManager.default.fileExists(atPath: $0.path) } ?? urls[1]
    }

    private func isOwn(_ url: URL, id: String) -> Bool {
        guard let data = try? Data(contentsOf: url), var file = try? Self.read(data) else { return false }
        if let owner = file.macID { return owner == id }
        file.macID = macID
        return file == self
    }

    /// The same settings always give the same bytes, so a backup is only rewritten when something changed.
    public func backupData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// iCloud Drive's Credential Harbor folder, when iCloud Drive is on.
    public static var iCloudFolder: URL? {
        let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return FileManager.default.fileExists(atPath: drive.path) ? drive.appendingPathComponent("Credential Harbor") : nil
    }

    /// Reads a file and refuses anything that isn't a well-formed Harbor settings file.
    public static func read(_ data: Data) throws -> SettingsFile {
        guard let file = try? JSONDecoder().decode(SettingsFile.self, from: data), file.format == format else {
            throw HarborError.usage("That isn't a Credential Harbor settings file.")
        }
        guard file.version == 1 else { throw HarborError.usage("This settings file is from a newer Credential Harbor. Update this Mac first.") }
        for agent in file.agents {
            guard !agent.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw HarborError.usage("The file has an agent with no name.") }
            if let bad = agent.allowed.first(where: { !Vault.isValidAlias($0) }) { throw HarborError.invalidAlias(bad) }
            if let bad = (agent.links + (agent.pendingLinks ?? [])).first(where: { !$0.hasPrefix("/") }) { throw HarborError.usage("Linked app \(bad) isn't a full path.") }
        }
        if let export = file.logExport, !export.credential.isEmpty, !Vault.isValidAlias(export.credential) { throw HarborError.invalidAlias(export.credential) }
        guard (1...3650).contains(file.options.retentionDays) else { throw HarborError.usage("The file's activity retention (\(file.options.retentionDays) days) is out of range.") }
        if let bad = file.notes.keys.first(where: { !Vault.isValidAlias($0) }) { throw HarborError.invalidAlias(bad) }
        return file
    }

    /// `incoming` merged into `self`: agents matched by name take the file's type, credentials and
    /// pause; agents only on this Mac stay; the file's notes, options and log export win.
    /// 1.7 (owner decision): linked apps never take effect from a file. Harbor trusts a link by its path
    /// alone, and the same path can hold a different app on another Mac, so the file's links arrive
    /// switched off (`pendingLinks`) until the owner turns each on here. This Mac's own links stay.
    public func merging(_ incoming: SettingsFile) -> SettingsFile {
        var result = self
        for agent in incoming.agents {
            let i = result.agents.firstIndex { $0.name == agent.name }
            let kept = i.map { result.agents[$0].links } ?? []
            let offered = agent.links + (agent.pendingLinks ?? []) + (i.flatMap { result.agents[$0].pendingLinks } ?? [])
            var pending: [String] = []
            for link in offered where !kept.contains(link) && !pending.contains(link) { pending.append(link) }
            let merged = Agent(name: agent.name, kind: agent.kind, allowed: agent.allowed, paused: agent.paused, links: kept, pendingLinks: pending)
            if let i { result.agents[i] = merged } else { result.agents.append(merged) }
        }
        result.notes.merge(incoming.notes.filter { !$0.value.isEmpty }) { _, new in new }
        result.options = incoming.options
        if let export = incoming.logExport { result.logExport = export }
        return result
    }

    /// What importing `incoming` would change, one line each, for the owner to review first.
    /// Access changes come first: they take effect as soon as the import is applied.
    public func changes(importing incoming: SettingsFile) -> [String] { changes(to: merging(incoming)) }

    /// The same list for any result, e.g. what following another Mac would change.
    public func changes(to after: SettingsFile) -> [String] {
        var lines: [String] = []
        for agent in after.agents {
            guard let old = agents.first(where: { $0.name == agent.name }) else {
                lines.append("New agent \(agent.name) (\(agent.kind))\(agent.paused ? ", paused" : ""), no key yet\(agent.allowed.isEmpty ? "" : ": may use \(agent.allowed.joined(separator: ", "))")")
                if let pending = agent.pendingLinks { lines.append("  linked apps, switched off until you turn them on here: \(pending.joined(separator: ", "))") }
                continue
            }
            let granted = agent.allowed.filter { !old.allowed.contains($0) }, revoked = old.allowed.filter { !agent.allowed.contains($0) }
            let offered = (agent.pendingLinks ?? []).filter { !(old.pendingLinks ?? []).contains($0) }
            if !granted.isEmpty { lines.append("\(agent.name) may now use \(granted.joined(separator: ", "))") }
            if old.paused && !agent.paused { lines.append("\(agent.name) is unpaused") }
            if !offered.isEmpty { lines.append("\(agent.name) gets linked apps switched off until you turn them on here: \(offered.joined(separator: ", "))") }
            if !revoked.isEmpty { lines.append("\(agent.name) loses \(revoked.joined(separator: ", "))") }
            if !old.paused && agent.paused { lines.append("\(agent.name) is paused") }
            if old.kind != agent.kind { lines.append("\(agent.name) becomes type \(agent.kind)") }
        }
        if !options.containers && after.options.containers { lines.append("Containers (Docker) turns on: Harbor listens on 127.0.0.1:\(Wire.tcpPort)") }
        if options.containers && !after.options.containers { lines.append("Containers (Docker) turns off") }
        if let export = after.logExport, export != logExport {
            lines.append(export.kind == "Off" || export.target.isEmpty ? "Log export turns off"
                         : "Log export sends every call to \(export.kind) \(export.target)\(export.credential.isEmpty ? "" : ", signing in with \(export.credential)")")
        }
        if options.pauseAll != after.options.pauseAll { lines.append(after.options.pauseAll ? "Pause all turns on" : "Pause all turns off") }
        let notes = Set(self.notes.keys).union(after.notes.keys).filter { self.notes[$0] != after.notes[$0] }.count
        if notes > 0 { lines.append("\(notes) credential note\(notes == 1 ? "" : "s") updated") }
        let o = options, n = after.options
        if o.retentionDays != n.retentionDays {
            lines.append("Activity is kept for \(n.retentionDays) days instead of \(o.retentionDays)\(n.retentionDays < o.retentionDays ? ": older activity on this Mac is deleted" : "")")
        }
        if o.notify != n.notify { lines.append("Notifications change to “\(n.notify)”") }
        if o.theme != n.theme { lines.append("Theme changes to \(n.theme)") }
        return lines
    }

    // MARK: Following another Mac (1.7)

    /// One look at the followed Mac's backup. The file sits in iCloud Drive, where it could be edited by hand, so
    /// nothing in it may grant access or delete anything by itself: that part waits for the owner.
    public struct FollowStep: Equatable {
        /// This Mac's settings with only the parts that need no review.
        public var apply: SettingsFile
        /// Everything the followed Mac changed, access included. Used only after the owner's OK.
        public var full: SettingsFile
        /// What `full` adds to `apply`, one line each. Empty: nothing to review.
        public var waiting: [String]
        /// The new baseline: what has been taken over so far.
        public var base: SettingsFile
    }

    /// Carries over only what changed on the followed Mac since `base`, so settings that differ on purpose here stay.
    /// Taken over at once: notes, theme, notifications, longer retention, and linked apps (which arrive switched off).
    /// Waiting: agents, credentials they may use, pausing, containers, log export and shorter retention (deletes activity).
    public func followStep(_ new: SettingsFile, since base: SettingsFile) -> FollowStep {
        var full = self
        for agent in new.agents {
            let was = base.agents.first { $0.name == agent.name }
            guard agent != was else { continue }
            let offered = agent.links + (agent.pendingLinks ?? []), known = (was?.links ?? []) + (was?.pendingLinks ?? [])
            guard let i = full.agents.firstIndex(where: { $0.name == agent.name }) else {
                // An agent the owner removed from this Mac stays removed.
                if was == nil { full.agents.append(Agent(name: agent.name, kind: agent.kind, allowed: agent.allowed, paused: agent.paused, links: [], pendingLinks: offered)) }
                continue
            }
            let before = was?.allowed ?? []
            let kept = full.agents[i].allowed.filter { agent.allowed.contains($0) || !before.contains($0) }
            full.agents[i].allowed = Set(kept + agent.allowed.filter { !before.contains($0) }).sorted()
            if let was, was.paused != agent.paused { full.agents[i].paused = agent.paused }
            if let was, was.kind != agent.kind { full.agents[i].kind = agent.kind }
            var pending = full.agents[i].pendingLinks ?? []
            for link in offered where !known.contains(link) && !full.agents[i].links.contains(link) && !pending.contains(link) { pending.append(link) }
            full.agents[i].pendingLinks = pending.isEmpty ? nil : pending
        }
        for alias in Set(new.notes.keys).union(base.notes.keys) where new.notes[alias] != base.notes[alias] { full.notes[alias] = new.notes[alias] }
        let o = base.options, n = new.options
        if o.pauseAll != n.pauseAll { full.options.pauseAll = n.pauseAll }
        if o.notify != n.notify { full.options.notify = n.notify }
        if o.retentionDays != n.retentionDays { full.options.retentionDays = n.retentionDays }
        if o.theme != n.theme { full.options.theme = n.theme }
        if o.containers != n.containers { full.options.containers = n.containers }
        if let export = new.logExport, export != base.logExport { full.logExport = export }

        var apply = self
        apply.notes = full.notes
        apply.options.notify = full.options.notify
        apply.options.theme = full.options.theme
        let keepsMore = full.options.retentionDays >= options.retentionDays
        if keepsMore { apply.options.retentionDays = full.options.retentionDays }
        for i in apply.agents.indices { apply.agents[i].pendingLinks = full.agents[i].pendingLinks }

        let waiting = apply.changes(to: full)
        var newBase = new
        if !waiting.isEmpty { // move the baseline only past the parts taken over now
            newBase = base
            newBase.macID = new.macID
            newBase.notes = new.notes
            newBase.options.notify = n.notify
            newBase.options.theme = n.theme
            if keepsMore { newBase.options.retentionDays = n.retentionDays }
            for i in newBase.agents.indices {
                guard let agent = new.agents.first(where: { $0.name == newBase.agents[i].name }) else { continue }
                newBase.agents[i].links = agent.links; newBase.agents[i].pendingLinks = agent.pendingLinks
            }
        }
        return FollowStep(apply: apply, full: full, waiting: waiting, base: newBase)
    }
}
