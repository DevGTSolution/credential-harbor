import AppKit
import HarborCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Theme

/// Colors for one look. Harbor is the default, taken from the lighthouse-key logo.
struct Palette {
    let bg, bg2, card, line, top, danger, accent, accentGlow, onAccent, text, muted, good: Color
    let dark: Bool?   // nil follows the Mac's light or dark appearance
}

enum ThemeName: String, Codable, CaseIterable, Identifiable {
    case harbor = "Harbor", system = "System", midnight = "Midnight", ember = "Ember", daylight = "Daylight"
    var id: String { rawValue }

    var palette: Palette {
        switch self {
        case .harbor:
            Palette(bg: Color(hex: 0x0E1A33), bg2: Color(hex: 0x172848), card: Color(hex: 0x1B2E52), line: .white.opacity(0.07),
                    top: Color(hex: 0xA3192B), danger: Color(hex: 0xFF7F88), accent: Color(hex: 0xE2BC6E), accentGlow: Color(hex: 0xF6D58E),
                    onAccent: Color(hex: 0x0E1A33), text: Color(hex: 0xF3EBDD), muted: Color(hex: 0x9AA6BF), good: Color(hex: 0x4CC38A), dark: true)
        case .system:
            Palette(bg: Color(nsColor: .windowBackgroundColor), bg2: Color(nsColor: .windowBackgroundColor), card: Color(nsColor: .controlBackgroundColor),
                    line: Color(nsColor: .separatorColor), top: Color(nsColor: .windowBackgroundColor), danger: Color(nsColor: .systemRed),
                    accent: .accentColor, accentGlow: .accentColor, onAccent: .white, text: Color(nsColor: .labelColor),
                    muted: Color(nsColor: .secondaryLabelColor), good: Color(nsColor: .systemGreen), dark: nil)
        case .midnight:
            Palette(bg: Color(hex: 0x0B1220), bg2: Color(hex: 0x111B2E), card: Color(hex: 0x16233B), line: .white.opacity(0.07),
                    top: Color(hex: 0x1F4E79), danger: Color(hex: 0xFF7F82), accent: Color(hex: 0x5EC4D6), accentGlow: Color(hex: 0x9BE3EE),
                    onAccent: Color(hex: 0x0B1220), text: Color(hex: 0xE6EEF7), muted: Color(hex: 0x8C9BB3), good: Color(hex: 0x4CC38A), dark: true)
        case .ember:
            Palette(bg: Color(hex: 0x141210), bg2: Color(hex: 0x1E1A17), card: Color(hex: 0x27211C), line: .white.opacity(0.07),
                    top: Color(hex: 0x7A2E12), danger: Color(hex: 0xFF7F82), accent: Color(hex: 0xF0A04B), accentGlow: Color(hex: 0xF7C98B),
                    onAccent: Color(hex: 0x141210), text: Color(hex: 0xF2E9E1), muted: Color(hex: 0xA39A90), good: Color(hex: 0x6CC08B), dark: true)
        case .daylight:
            Palette(bg: Color(hex: 0xF6F3EE), bg2: Color(hex: 0xEEE8DE), card: .white, line: .black.opacity(0.08),
                    top: Color(hex: 0xD9B8BC), danger: Color(hex: 0xB0263A), accent: Color(hex: 0x86600F), accentGlow: Color(hex: 0x86600F),
                    onAccent: .white, text: Color(hex: 0x1D2433), muted: Color(hex: 0x5B6478), good: Color(hex: 0x1F7A4C), dark: false)
        }
    }
}

/// The active palette. Model.pull() sets it from Settings; RootView re-renders on change.
enum Theme {
    static var current = ThemeName.harbor.palette
    static var bg: Color { current.bg }
    static var bg2: Color { current.bg2 }
    static var card: Color { current.card }
    static var line: Color { current.line }
    static var top: Color { current.top }
    static var danger: Color { current.danger }
    static var accent: Color { current.accent }
    static var accentGlow: Color { current.accentGlow }
    static var onAccent: Color { current.onAccent }
    static var text: Color { current.text }
    static var muted: Color { current.muted }
    static var good: Color { current.good }
    /// Text on an accent-tinted background; the system blue is too dim there in dark mode.
    static var onTint: Color { current.dark == nil ? current.text : current.accentGlow }
}

extension Color {
    init(hex: UInt32) { self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255) }
}

private extension View {
    func harborColors() -> some View {
        foregroundStyle(Theme.text)
            .tint(Theme.accent)
            .preferredColorScheme(Theme.current.dark.map { $0 ? .dark : .light })
    }

    // Each sheet has its own presentation, including the background and native control tint.
    func harborSheetStyle() -> some View {
        harborColors().presentationBackground(Theme.card)
    }
}

let aiInstructions = """
Credentials: never ask me for passwords. Use the `harbor` CLI (Credential Harbor, /Users/Shared/CredentialHarbor/bin/harbor). \
`harbor list` shows the credentials you may use, with notes. Run commands with them injected: \
`harbor run --stdin AI-NAME -- ssh host 'sudo -S -p "" cmd'`, `harbor run --askpass AI-NAME -- ssh user@host cmd`, \
`harbor run -- curl -u '{{AI-NAME.user}}:{{AI-NAME}}' URL`, `harbor run --env VAR='{{AI-NAME}}' -- cmd`. \
Output is redacted. If harbor exits 77, tell me which AI- name you need or what it said. \
Run `harbor doctor` first and confirm it names you as the agent and lists the credential you need. \
If your shell runs in a sandbox that blocks harbor's local socket (exit 69; e.g. Codex), request escalated access \
(Codex: sandbox_permissions "require_escalated", justification "Harbor needs its local socket") and let the \
approval mechanism decide; never bypass a denial or disable the sandbox globally. Then run only the command I \
asked for, the same way. Don't try to print or decode secrets. \
For scripts you write: declare credentials on a `# harbor: --env VAR={{AI-NAME}}` line near the top, run them with \
`harbor script ./file`, and check access first with `harbor check AI-NAME`. Never edit a script another agent or I \
approved in Harbor; ask me instead. \
`harbor help` has details.
"""

// MARK: - App

@main
struct HarborApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = Model()

    init() {
        SingleInstance.enforce()  // before the model opens the socket
        // Every text box here holds a command or a secret: macOS's curly quotes, dashes and text replacement break them.
        UserDefaults.standard.register(defaults: ["NSAutomaticQuoteSubstitutionEnabled": false,
                                                  "NSAutomaticDashSubstitutionEnabled": false,
                                                  "NSAutomaticTextReplacementEnabled": false])
    }

    var body: some Scene {
        // Harbor lives in the menu bar; the window opens on demand and the Dock icon shows only while it is open.
        Window("Credential Harbor", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 660)
                .onAppear { NSApp.setActivationPolicy(.regular) }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.suppressed)
        .commands { HarborCommands(model: model) }
        MenuBarExtra {
            HarborMenu().environmentObject(model)
        } label: {
            MenuBarIcon(model: model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var openWindow: () -> Void = {}   // set by the always-present menu bar icon

    static func openMain() {
        openWindow()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { Store.shared.flushEventsNow(); Exporter.shared.flush() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Self.openMain() }  // opening the app again from Finder or Spotlight shows the window
        return true
    }
}

/// The standard Mac menu items and shortcuts: Settings ⌘, · New ⌘N · Find ⌘F · pages ⌘1–4 · Help.
struct HarborCommands: Commands {
    @ObservedObject var model: Model

    private func show(_ section: Section) { model.section = section; AppDelegate.openMain() }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) { Button("Settings…") { show(.settings) }.keyboardShortcut(",") }
        CommandGroup(replacing: .newItem) {
            Button("New Credential…") { show(.credentials); model.addingCredential = true }.keyboardShortcut("n")
            Button("New Agent") { show(.agents); model.addAgent() }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("Find Credential") { show(.credentials); model.wantsSearch = true }.keyboardShortcut("f")
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(Section.allCases.enumerated()), id: \.element) { index, section in
                Button(section.rawValue) { show(section) }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
        }
        CommandGroup(replacing: .help) {
            Link("Credential Harbor Help", destination: URL(string: "https://github.com/DevGTSolution/credential-harbor/blob/main/docs/guide.md")!)
        }
    }
}

struct MenuBarIcon: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: model.brokerError == nil ? "lock.shield" : "exclamationmark.shield")
            .accessibilityLabel(model.brokerError == nil ? "Credential Harbor" : "Credential Harbor, not serving agents")
            .onAppear { AppDelegate.openWindow = { openWindow(id: "main") } }
    }
}

struct HarborMenu: View {
    @EnvironmentObject var model: Model
    var body: some View {
        if let error = model.brokerError { Text("Not serving agents: \(error)") } else { Text("Serving agents") }
        if !model.otherCopies.isEmpty {
            Text("⚠︎ \(model.otherCopies.count) other cop\(model.otherCopies.count == 1 ? "y" : "ies") of Harbor running")
            Button("Quit Other Copies") { model.quitOtherCopies() }
        }
        if let review = model.followReview {
            Button("Review \(review.lines.count) Change\(review.lines.count == 1 ? "" : "s") from \(review.mac)…") { AppDelegate.openMain(); model.transfer = .review(review) }
        }
        let agents = model.config.agents.count, credentials = model.approved.count
        Text("\(agents) agent\(agents == 1 ? "" : "s") · \(credentials) credential\(credentials == 1 ? "" : "s")")
        let recent = Array(model.events.suffix(3).reversed())
        if !recent.isEmpty {
            Divider()
            ForEach(recent) { event in
                let mark = event.ok == nil ? "…" : event.ok! ? "✓" : "✕"
                Text("\(mark) \(event.agent): \(event.aliases.joined(separator: ", ")) · \(event.date.formatted(date: .omitted, time: .shortened))")
            }
        }
        Divider()
        Button("Open Credential Harbor") { AppDelegate.openMain() }.keyboardShortcut("o")
        Button("Activity") { model.section = .activity; AppDelegate.openMain() }
        Divider()
        Button("Quit Credential Harbor (Agents Lose Access)") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum Section: String, CaseIterable, Identifiable {
    case credentials = "Credentials", agents = "Agents", activity = "Activity", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .credentials: "key.fill"
        case .agents: "person.2.fill"
        case .activity: "waveform.path.ecg"
        case .settings: "gearshape.fill"
        }
    }
}

// MARK: - Model

@MainActor
final class Model: ObservableObject {
    @Published var config = Config()
    @Published var events: [Event] = []
    @Published var approved: [VaultEntry] = []
    @Published var candidates: [Candidate] = []
    @Published var unmigrated: [VaultEntry] = []
    @Published var leftovers: [String] = []
    @Published var migrating = false
    @Published var section: Section = .credentials { didSet { if section != oldValue { banner = nil } } }
    @Published var selectedCredential: String?
    @Published var selectedAgent: UUID?
    @Published var revealedKey: (agent: Agent, key: String)?
    @Published var addingCredential = false
    @Published var testing: Set<String> = []
    /// 1.7: a banner clears itself after 12 s, and on leaving the page, so an old success can't sit over new work.
    @Published var banner: String? { didSet { scheduleBannerClear() } }
    private var bannerClear: DispatchWorkItem?
    private func scheduleBannerClear() {
        bannerClear?.cancel()
        guard let shown = banner else { return }
        let work = DispatchWorkItem { [weak self] in if self?.banner == shown { self?.banner = nil } }
        bannerClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }
    @Published var wantsSearch = false          // ⌘F
    @Published var transfer: Transfer?          // the restore, review or new-Mac sheet
    @Published var followReview: SettingsReview? // changes on the followed Mac that wait for the owner
    @Published var followStatus = ""
    @Published var deciding = false             // Apply or Skip is reading the followed Mac's backup again
    @Published var brokerError: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var exportStatus = ""
    @Published var otherCopies: [String] = []   // paths of other running Harbor copies

    init() {
        // test6 F2: a copy that lost the launch race (another one began serving after our check) quits here,
        // before its window can show editable controls beside the real one.
        if let pid = SingleInstance.brokerPID(), pid != getpid() { SingleInstance.yield(to: pid) }
        do { try Broker.start() } catch { brokerError = "\(error)" }
        Store.shared.onChange = { [weak self] in Task { @MainActor in self?.pull() } }
        Exporter.shared.onStatus = { [weak self] status in Task { @MainActor in self?.exportStatus = status } }  // also starts its retry timer
        reload()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in Store.shared.prune(); self?.runDueTests() }
        }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkCopies() } }
        checkCopies()
        runDueTests()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkFollowed() } }
        checkFollowed()
    }

    /// Notices other running copies (an older build or a rollback copy started at login) and a stolen socket.
    func checkCopies() {
        otherCopies = SingleInstance.others().map { "\($0.bundleURL?.path ?? "Credential Harbor") (pid \($0.processIdentifier))" }  // test6 F2: same path twice was unreadable
        if brokerError == nil, !Broker.ownsSocket {
            brokerError = "Another copy of Credential Harbor took over the socket, so agents reach that copy. Use Quit Other Copies."
        }
    }

    /// Quits the other copies, then takes the socket back if one of them had replaced it.
    func quitOtherCopies() {
        Task {
            await SingleInstance.quitOthers()
            if !Broker.ownsSocket {
                do { try Broker.start(); brokerError = nil; banner = "Quit the other copies. This copy serves agents again." }
                catch { brokerError = "\(error)" }
            } else { banner = "Quit the other copies." }
            checkCopies()
        }
    }

    func pull() {
        (config, events) = Store.shared.snapshot()
        Theme.current = config.settings.theme.palette
        Broker.setTCP(config.settings.allowTCP)
        scheduleBackup()
    }

    // MARK: iCloud backup (1.7)
    @Published var backupStatus = ""
    private var backupTimer: Timer?

    /// pull() runs on every request too (last-used times), so wait 5 s for things to settle, then write only if
    /// the settings file itself changed. No secrets, keys or activity are in it.
    private func scheduleBackup() {
        backupTimer?.invalidate()
        guard config.settings.iCloudBackup else { backupStatus = "Off. Nothing is backed up."; return }
        backupTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in Task { @MainActor in self?.backUp() } }
    }

    func backUp() {
        guard config.settings.iCloudBackup else { return }
        guard let folder = SettingsFile.backupFolder else { backupStatus = "iCloud Drive is off on this Mac, so nothing is backed up. Turn it on in System Settings → Apple Account → iCloud."; return }
        do {
            // Looked up every time: iCloud can bring in a file from another Mac with this name after this one was written.
            var mine = settingsFile
            let url = mine.ownBackup(in: folder, mac: Host.current().localizedName ?? "", id: SettingsFile.thisMacID)
            mine.macID = SettingsFile.thisMacID
            let data = try mine.backupData()
            if (try? Data(contentsOf: url)) == data { if backupStatus.hasPrefix("Backed up") { return } } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            }
            backupStatus = "Backed up to iCloud Drive/Credential Harbor/Backups/\(url.lastPathComponent) at \(Date().formatted(date: .omitted, time: .shortened))."
        } catch { backupStatus = "Backup failed: \(error.localizedDescription). Harbor tries again after the next change." }
    }

    func restoreFromICloud() {
        guard SettingsFile.backupFolder != nil else { banner = "iCloud Drive is off on this Mac. Turn it on in System Settings → Apple Account → iCloud, then try again."; return }
        transfer = .pick(newMac: false)
    }

    // MARK: Following another Mac (1.7)

    /// Every Mac's backup in iCloud Drive, this one's last.
    func macBackups() -> [MacBackup] {
        guard let folder = SettingsFile.backupFolder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return [] }
        let own = settingsFile.ownBackup(in: folder, mac: Host.current().localizedName ?? "", id: SettingsFile.thisMacID).lastPathComponent
        return files.filter { $0.pathExtension == "json" }.map { url in
            MacBackup(url: url, date: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, isThisMac: url.lastPathComponent == own)
        }.sorted { ($0.isThisMac ? 1 : 0, $0.mac) < ($1.isThisMac ? 1 : 0, $1.mac) }
    }

    /// Shown once, on a Mac where nothing is set up yet and another Mac has a backup.
    /// Credentials don't count: iCloud Keychain can bring them before Harbor is first opened.
    func offerNewMacSetup() {
        guard transfer == nil, config.setupDone != true, config.following == nil,
              config.agents.allSatisfy({ $0.keyHash == nil && $0.links.isEmpty && $0.allowed.isEmpty && ($0.restoredLinks ?? []).isEmpty }),
              macBackups().contains(where: { !$0.isThisMac }) else { return }
        transfer = .pick(newMac: true)
    }

    func finishSetup() { transfer = nil; if config.setupDone != true { update { $0.setupDone = true } } }

    /// Reads off the main thread: iCloud may have to download the file first.
    nonisolated private static func readBackup(_ url: URL) throws -> SettingsFile {
        var problem: NSError?, result: Result<SettingsFile, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, error: &problem) { real in result = Result { try SettingsFile.read(Data(contentsOf: real)) } }
        if let problem { throw problem }
        return try result!.get()
    }

    /// The chosen backup, as a list of changes to confirm.
    func openBackup(_ backup: MacBackup) {
        Task.detached {
            let read = Result { try Self.readBackup(backup.url) }
            await MainActor.run {
                do {
                    let incoming = try read.get()
                    let isThisMac = backup.isThisMac || incoming.macID == SettingsFile.thisMacID  // also from before this Mac was renamed
                    self.transfer = .review(SettingsReview(mac: isThisMac ? "this Mac's backup" : backup.mac, lines: self.settingsFile.changes(importing: incoming), incoming: incoming,
                                                           followFile: isThisMac ? nil : backup.url.lastPathComponent, isFollowUpdate: false))
                } catch { self.transfer = nil; self.banner = "Can't read \(backup.mac)'s backup: \(error)" }
            }
        }
    }

    /// The same review worked out again from what is true now; nil when the followed Mac took its changes back.
    func current(_ review: SettingsReview) -> SettingsReview? {
        guard !review.isFollowUpdate else { return followReview?.followFile == review.followFile ? followReview : nil }
        return SettingsReview(mac: review.mac, lines: settingsFile.changes(importing: review.incoming), incoming: review.incoming, followFile: review.followFile, isFollowUpdate: false)
    }

    /// True once the list on screen is no longer what Apply would do. The owner's OK covers only what they read.
    func isStale(_ review: SettingsReview) -> Bool { current(review)?.lines != review.lines }

    /// Import or restore, only from the review sheet. A followed Mac's waiting changes go through `decide`.
    func apply(_ review: SettingsReview, follow: Bool) {
        guard !review.isFollowUpdate, !isStale(review) else { return }  // stale: the sheet says so and offers the new list
        transfer = nil
        apply(settingsFile.merging(review.incoming))
        let stopped = !follow && review.followFile != nil && config.following?.file == review.followFile
        update { config in
            config.setupDone = true
            if follow, let file = review.followFile { config.following = Following(file: file, base: review.incoming) }
            if stopped { config.following = nil }
        }
        banner = (review.lines.isEmpty ? "This Mac already matches \(review.mac)." : "Imported \(review.lines.count) change\(review.lines.count == 1 ? "" : "s") from \(review.mac).")
            + (follow && review.followFile != nil ? " Following it from now on." : stopped ? " No longer following it." : "")
        followReview = nil
        if config.following == nil { followStatus = "" }
        checkFollowed()
    }

    /// Apply or Skip for a followed Mac's waiting changes. Reads its backup again first, and goes ahead only if
    /// the list the owner read is still the whole list. Skip leaves this Mac as it is and doesn't ask about them again.
    func decide(_ review: SettingsReview, apply applying: Bool) {
        guard !deciding, let file = config.following?.file, file == review.followFile, let folder = SettingsFile.backupFolder else { return }
        deciding = true
        let url = folder.appendingPathComponent(file)
        Task.detached {
            let read = Result { try Self.readBackup(url) }
            await MainActor.run {
                self.deciding = false
                guard self.transfer == .review(review) else { return }  // closed with Later meanwhile
                guard self.take(read, from: file) else { self.transfer = nil; self.banner = "Nothing was changed. \(self.followStatus)"; return }
                guard let now = self.followReview, now.lines == review.lines, let base = self.config.following?.base else { return }  // the sheet shows it's stale
                self.transfer = nil; self.followReview = nil
                if applying { self.apply(self.settingsFile.followStep(now.incoming, since: base).full) }
                self.update { $0.following?.base = now.incoming }
                self.banner = applying ? "Applied \(now.lines.count) change\(now.lines.count == 1 ? "" : "s") from \(now.mac)."
                                       : "Skipped. Harbor asks again when \(now.mac) changes something else."
                self.checkFollowed()
            }
        }
    }

    func stopFollowing() {
        guard let mac = config.following?.mac else { return }
        update { $0.following = nil }
        followReview = nil; followStatus = ""
        banner = "Stopped following \(mac). This Mac keeps its current settings."
    }

    func checkFollowed() {
        guard let following = config.following else { return }
        guard let folder = SettingsFile.backupFolder else { followStatus = "iCloud Drive is off on this Mac, so changes don't arrive."; return }
        let url = folder.appendingPathComponent(following.file)
        Task.detached {
            let read = Result { try Self.readBackup(url) }
            await MainActor.run { _ = self.take(read, from: following.file) }
        }
    }

    /// False if the backup couldn't be used; `followStatus` then says why.
    private func take(_ read: Result<SettingsFile, Error>, from file: String) -> Bool {
        guard let following = config.following, following.file == file else { return false }  // stopped or switched meanwhile
        guard let new = try? read.get() else {
            followStatus = FileManager.default.fileExists(atPath: SettingsFile.backupFolder?.appendingPathComponent(file).path ?? "")
                ? "\(following.mac)'s backup can't be read, so nothing was changed." : "\(following.mac)'s backup isn't in iCloud Drive. Is its backup turned on?"
            return false
        }
        guard following.base.macID == nil || new.macID == following.base.macID else {
            followReview = nil
            followStatus = "This backup now comes from a different Mac named \(following.mac), so nothing was changed. Use Restore from iCloud… to choose again."
            return false
        }
        let mine = settingsFile, step = mine.followStep(new, since: following.base)
        if step.apply != mine { apply(step.apply) }
        if step.base != following.base { update { $0.following?.base = step.base } }
        let review = step.waiting.isEmpty ? nil : SettingsReview(mac: following.mac, lines: step.waiting, incoming: new, followFile: file, isFollowUpdate: true)
        if review != followReview { followReview = review }
        followStatus = review.map { "\($0.lines.count) change\($0.lines.count == 1 ? "" : "s") waiting for your review." }
            ?? "Up to date. Checked at \(Date().formatted(date: .omitted, time: .shortened))."
        return true
    }

    func reload() {
        pull()
        do {
            approved = try Vault.entries()
            let names = Set(approved.map(\.alias))
            candidates = try Vault.candidates().filter { !names.contains($0.alias) }
            unmigrated = try Vault.unmigrated()
            leftovers = try Vault.leftovers()
        } catch { banner = "\(error)" }
        if selectedCredential == nil { selectedCredential = approved.first?.alias }
        if selectedAgent == nil { selectedAgent = config.agents.first?.id }
    }

    func update(_ change: (inout Config) -> Void) { Store.shared.update(change); pull() }

    func meta(_ alias: String) -> CredentialMeta { config.credentials[alias] ?? CredentialMeta() }
    func agent(_ id: UUID?) -> Agent? { config.agents.first { $0.id == id } }

    func binding<T>(alias: String, _ path: WritableKeyPath<CredentialMeta, T>) -> Binding<T> {
        Binding(get: { self.meta(alias)[keyPath: path] },
                set: { value in self.update { $0.credentials[alias, default: CredentialMeta()][keyPath: path] = value } })
    }

    func binding<T>(agent id: UUID, _ path: WritableKeyPath<Agent, T>) -> Binding<T> {
        Binding(get: { self.agent(id)?[keyPath: path] ?? Agent(name: "", kind: .other)[keyPath: path] },
                set: { value in self.update { config in
                    if let index = config.agents.firstIndex(where: { $0.id == id }) { config.agents[index][keyPath: path] = value }
                } })
    }

    func allows(_ agentID: UUID, _ alias: String) -> Binding<Bool> {
        Binding(get: { self.agent(agentID)?.allowed.contains(alias) ?? false },
                set: { on in self.update { config in
                    guard let index = config.agents.firstIndex(where: { $0.id == agentID }) else { return }
                    if on { config.agents[index].allowed.insert(alias) } else { config.agents[index].allowed.remove(alias) }
                } })
    }

    /// Off the main thread: reading the original item can sit on a macOS prompt.
    func approve(_ item: Candidate) {
        banner = "Waiting for macOS to allow reading \(item.alias)… (the Keychain dialog may be behind other windows)"
        Task.detached {
            let error: String? = { do { try Vault.approve(item); return nil } catch { return "\(error)" } }()
            await MainActor.run {
                self.banner = error ?? "Approved \(item.alias). Tick which agents may use it."
                self.reload(); if error == nil { self.selectedCredential = item.alias }
            }
        }
    }

    /// One macOS prompt per credential (this build isn't on the old copies' access list), then never again.
    func migrateAll() {
        guard !migrating else { return }
        migrating = true
        let items = unmigrated
        Task.detached {
            var failed: [String] = []
            for (index, entry) in items.enumerated() {
                await MainActor.run { self.banner = "Moving \(entry.alias) (\(index + 1) of \(items.count))… allow it in the macOS dialog." }
                do { try Vault.migrate(entry) } catch { failed.append("\(entry.alias): \(error)") }
            }
            let failures = failed
            await MainActor.run {
                self.migrating = false
                self.banner = failures.isEmpty ? "Moved \(items.count) credential\(items.count == 1 ? "" : "s"). macOS won't ask again." : "Not moved: \(failures.joined(separator: "; "))"
                self.reload()
            }
        }
    }

    func removeLeftovers() {
        do {
            let count = try Vault.removeLeftovers()
            banner = "Removed \(count) old login-keychain cop\(count == 1 ? "y" : "ies"). Your credentials are unchanged."
        } catch { banner = "\(error)" }
        reload()
    }

    func setSynced(_ entry: VaultEntry, _ on: Bool) {
        do {
            try Vault.save(alias: entry.alias, username: entry.username, secret: try Vault.secret(entry.alias), synced: on)
            banner = on ? "\(entry.alias) now syncs through iCloud Keychain to your other Macs running Harbor." : "\(entry.alias) is on this Mac only now. Other Macs lose their synced copy."
        } catch { banner = "\(error)" }
        reload()
    }

    func add(alias: String, username: String, note: String, secret: String, test: String = "", host: String = "", synced: Bool = false) {
        do {
            try Vault.save(alias: alias, username: username, secret: secret, synced: synced)
            update {
                $0.credentials[alias, default: CredentialMeta()].note = note
                $0.credentials[alias, default: CredentialMeta()].test = test  // test6 F4: set in the Add sheet
                $0.credentials[alias, default: CredentialMeta()].hostText = host
            }
            banner = "Saved \(alias)\(synced ? ", syncing through iCloud Keychain" : " on this Mac only")\(test.isEmpty ? "" : "; Run Test is on its page"). Tick which agents may use it."
            selectedCredential = alias
        } catch { banner = "\(error)" }
        reload()
    }

    /// Rotation or a changed username: same name, note and agent ticks. `secret` nil keeps the current one.
    func edit(_ entry: VaultEntry, username: String, secret: String?, retest: Bool) {
        do {
            try Vault.save(alias: entry.alias, username: username, secret: try secret ?? Vault.secret(entry.alias), synced: entry.synced)
            if secret != nil { update { $0.credentials[entry.alias, default: CredentialMeta()].replaced = Date() } }
            if username != entry.username { update { $0.credentials[entry.alias, default: CredentialMeta()].renamed = Date() } }
            let what = [username != entry.username ? "username" : nil, secret != nil ? "secret" : nil].compactMap { $0 }.joined(separator: " and ")
            banner = "Changed \(entry.alias)'s \(what). Agents keep access and get the new value on their next request."
        } catch { banner = "\(error)"; reload(); return }
        reload()
        if retest { runTest(entry.alias) }
    }

    /// Approves a script (its current contents) for a credential locked to scripts.
    func approveScript(_ alias: String, path: String) {
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let hash = Store.fileHash(path) else { banner = "Can't read \(path)."; return }
        update { config in
            var pins = config.credentials[alias, default: CredentialMeta()].scripts ?? [:]
            pins[path] = hash
            config.credentials[alias, default: CredentialMeta()].scripts = pins
        }
        banner = "\(alias) now works only through approved scripts, including \((path as NSString).lastPathComponent)."
    }

    func removeScript(_ alias: String, path: String) {
        update { $0.credentials[alias, default: CredentialMeta()].scripts?[path] = nil }
    }

    func chooseScript(for alias: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.message = "Choose a script that may use \(alias). If the file changes later, Harbor refuses it until you approve it again."
        if panel.runModal() == .OK, let url = panel.url { approveScript(alias, path: url.path) }
    }

    func revoke(_ alias: String) {
        do {
            try Vault.remove(alias)
            update { config in
                config.credentials[alias] = nil
                for index in config.agents.indices { config.agents[index].allowed.remove(alias) }
            }
            banner = "Revoked \(alias). The original Keychain item, if any, is untouched."
            selectedCredential = nil
        } catch { banner = "\(error)" }
        reload()
    }

    func addAgent() {
        // 1.7: reuse an untouched "New agent" instead of stacking identical rows.
        if let blank = config.agents.first(where: { $0.name.hasPrefix("New agent") && $0.keyHash == nil && $0.links.isEmpty && $0.allowed.isEmpty }) {
            selectedAgent = blank.id; return
        }
        let agent = Agent(name: ActivityText.uniqueName("New agent", existing: config.agents.map(\.name)), kind: .other)
        update { $0.agents.append(agent) }
        selectedAgent = agent.id
    }

    func removeAgent(_ id: UUID) {
        selectedAgent = config.agents.first { $0.id != id }?.id // move off it before it disappears
        // Only the file Harbor recorded writing for this agent; never a path derived from its name.
        if let file = agent(id)?.keyFile, !KeyFile.reserved.contains(file) { try? FileManager.default.removeItem(atPath: file) }
        update { $0.agents.removeAll { $0.id == id } }
    }

    func generateKey(_ id: UUID) {
        guard let agent = agent(id) else { return }
        revealedKey = (agent, Store.shared.newKey(for: id))
        pull()
    }

    /// Runs as the owner with the credential on stdin, in $HARBOR_PASSWORD/$HARBOR_USER, and for ssh/sudo -A prompts.
    func runTest(_ alias: String) {
        let command = meta(alias).test, host = meta(alias).host ?? ""
        guard !command.isEmpty, !testing.contains(alias) else { return }
        testing.insert(alias)
        Task.detached {
            let health: Health
            do {
                let secret = try Vault.secret(alias), user = try Vault.username(alias)
                let spec = RunSpec(env: ["HARBOR_PASSWORD": "{{\(alias)}}", "HARBOR_USER": "{{\(alias).user}}",
                                         "HARBOR_HOST": host],
                                   askpass: alias, stdin: alias, command: ["/bin/sh", "-c", command])
                let collected = OutputBox()
                let status = try Runner.execute(spec, secrets: [alias: secret], usernames: [alias: user],
                                                askpassExecutable: Wire.cliPath, timeout: 30) { data, _ in collected.append(data) }
                health = Health(ok: status == 0, date: Date(), output: status == 0 ? collected.text : "exit \(status)\n\(collected.text)")
            } catch { health = Health(ok: false, date: Date(), output: "\(error)") }
            await MainActor.run {
                self.update { $0.credentials[alias, default: CredentialMeta()].health = health }
                self.testing.remove(alias)
            }
        }
    }

    func runDueTests() {
        for entry in approved where !meta(entry.alias).test.isEmpty {
            if let last = meta(entry.alias).health?.date, Date().timeIntervalSince(last) < 86400 { continue }
            runTest(entry.alias)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { banner = "Launch at login: \(error.localizedDescription)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// 1.7 (F7): `agent` nil exports everything; otherwise only that agent's rows, the same ones Activity shows.
    /// The panel says scope and count before saving and opens in Downloads, never the iCloud backup folder.
    func exportLog(agent: String? = nil) {
        let rows = agent.map { name in events.filter { $0.agent == name } } ?? events
        let scope = ExportScope(agent: agent, count: rows.count, total: events.count)
        let panel = NSSavePanel()
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = scope.fileName
        panel.allowedContentTypes = [.json]
        panel.title = "Export activity"
        panel.message = scope.message
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder.iso.encode(rows).write(to: url); banner = "Exported \(scope.label) to \(url.lastPathComponent)." }
        catch { banner = "\(error)" }
    }

    /// The part of this Mac's config another Mac can use: no keys, secrets or health-check commands.
    private var settingsFile: SettingsFile {
        let s = config.settings
        return SettingsFile(agents: config.agents.map { .init(name: $0.name, kind: $0.kind.rawValue, allowed: $0.allowed.sorted(), paused: $0.paused, links: $0.links, pendingLinks: $0.restoredLinks) },
                            notes: config.credentials.compactMapValues { $0.note.isEmpty ? nil : $0.note },
                            options: .init(pauseAll: s.pauseAll, notify: s.notify.rawValue, retentionDays: s.retentionDays, theme: s.theme.rawValue, containers: s.allowTCP),
                            logExport: .init(kind: s.exportKind.rawValue, target: s.exportTarget, credential: s.exportCredential))
    }

    func exportSettings() {
        let panel = NSSavePanel()
        if let folder = SettingsFile.iCloudFolder, (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil { panel.directoryURL = folder }
        panel.nameFieldStringValue = "Harbor settings.json"
        panel.allowedContentTypes = [.json]
        panel.message = "Saves agents, which credentials each may use, notes and settings. No passwords or agent keys."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder.iso.encode(settingsFile).write(to: url); banner = "Exported settings to \(url.lastPathComponent). Import it on your other Mac." }
        catch { banner = "\(error)" }
    }

    /// Shows every change first: grants take effect as soon as they're applied.
    func importSettings() {
        let panel = NSOpenPanel()
        panel.directoryURL = SettingsFile.iCloudFolder
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a Harbor settings file exported from another Mac."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let incoming = try SettingsFile.read(Data(contentsOf: url)), lines = settingsFile.changes(importing: incoming)
            guard !lines.isEmpty else { banner = "Nothing to change: this Mac already matches \(url.lastPathComponent)."; return }
            transfer = .review(SettingsReview(mac: url.lastPathComponent, lines: lines, incoming: incoming, followFile: nil, isFollowUpdate: false))
        } catch { banner = "\(error)" }
    }

    private func apply(_ file: SettingsFile) {
        update { config in
            for agent in file.agents {
                let i = config.agents.firstIndex { $0.name == agent.name } ?? { config.agents.append(Agent(name: agent.name, kind: .other)); return config.agents.count - 1 }()
                config.agents[i].kind = AgentKind(rawValue: agent.kind) ?? .other
                config.agents[i].allowed = Set(agent.allowed)
                config.agents[i].paused = agent.paused
                config.agents[i].linkedApps = agent.links; config.agents[i].linkedApp = nil
                config.agents[i].restoredLinks = agent.pendingLinks
            }
            if let export = file.logExport {
                config.settings.exportKind = ExportKind(rawValue: export.kind) ?? config.settings.exportKind
                config.settings.exportTarget = export.target
                config.settings.exportCredential = export.credential
            }
            for (alias, note) in file.notes { config.credentials[alias, default: CredentialMeta()].note = note }
            for alias in config.credentials.keys where file.notes[alias] == nil { config.credentials[alias]?.note = "" }  // cleared on the followed Mac
            let o = file.options
            config.settings.pauseAll = o.pauseAll
            config.settings.notify = NotifyLevel(rawValue: o.notify) ?? config.settings.notify
            config.settings.retentionDays = o.retentionDays
            config.settings.theme = ThemeName(rawValue: o.theme) ?? config.settings.theme
            config.settings.allowTCP = o.containers
        }
    }

    func linkApp(_ id: UUID) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true // CLI agents live in dot folders, e.g. ~/.local/share/cursor-agent
        panel.allowedContentTypes = [.applicationBundle, .folder]
        panel.message = "Choose an app, or the folder a command-line agent runs from."
        panel.prompt = "Link"
        guard panel.runModal() == .OK, let path = panel.url?.resolvingSymlinksInPath().path else { return }
        let name = URL(fileURLWithPath: path).lastPathComponent
        if let other = config.agents.first(where: { $0.links.contains(path) && $0.id != id }) {
            banner = "\(name) is already linked to \(other.name)."; return
        }
        update { cfg in
            guard let i = cfg.agents.firstIndex(where: { $0.id == id }) else { return }
            var links = cfg.agents[i].links
            if !links.contains(path) { links.append(path) }
            cfg.agents[i].linkedApps = links; cfg.agents[i].linkedApp = nil
        }
        banner = "Linked \(name). harbor calls launched from it now count as \(agent(id)?.name ?? "this agent")."
    }

    /// A restored link becomes a real one only here, after the owner has seen it, and only if the app is on this Mac.
    func turnOnRestoredLink(_ id: UUID, _ path: String) {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard FileManager.default.fileExists(atPath: path) else { banner = "\(name) isn't on this Mac at \(path). Install it, or use Link App or Folder…"; return }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if let other = config.agents.first(where: { $0.links.contains(real) && $0.id != id }) { banner = "\(name) is already linked to \(other.name)."; return }
        update { cfg in
            guard let i = cfg.agents.firstIndex(where: { $0.id == id }) else { return }
            var links = cfg.agents[i].links
            if !links.contains(real) { links.append(real) }
            cfg.agents[i].linkedApps = links; cfg.agents[i].linkedApp = nil
            cfg.agents[i].restoredLinks = cfg.agents[i].restoredLinks?.filter { $0 != path }
            if cfg.agents[i].restoredLinks?.isEmpty == true { cfg.agents[i].restoredLinks = nil }
        }
        banner = "Linked \(name). harbor calls launched from it now count as \(agent(id)?.name ?? "this agent")."
    }

    func removeRestoredLink(_ id: UUID, _ path: String) {
        update { cfg in
            guard let i = cfg.agents.firstIndex(where: { $0.id == id }) else { return }
            cfg.agents[i].restoredLinks = cfg.agents[i].restoredLinks?.filter { $0 != path }
            if cfg.agents[i].restoredLinks?.isEmpty == true { cfg.agents[i].restoredLinks = nil }
        }
    }

    func unlink(_ id: UUID, _ path: String) {
        update { cfg in
            guard let i = cfg.agents.firstIndex(where: { $0.id == id }) else { return }
            cfg.agents[i].linkedApps = cfg.agents[i].links.filter { $0 != path }; cfg.agents[i].linkedApp = nil
        }
    }

    func scanKeychain() {
        let before = Set(candidates.map(\.alias))
        reload()
        let new = candidates.filter { !before.contains($0.alias) }.count
        banner = candidates.isEmpty
            ? "No unapproved AI- items in your Keychain. Name an item AI-Something to make it show up."
            : "Found \(candidates.count) AI- item\(candidates.count == 1 ? "" : "s") to approve\(new > 0 ? " (\(new) new)" : "")."
    }

    func install(agent: Agent, key: String) {
        if agent.kind == .other {
            let path = AgentKind.serviceKeyPath(for: agent.name)
            let owned = Dictionary(config.agents.compactMap { a in a.keyFile.map { (a.id.uuidString, $0) } }, uniquingKeysWith: { a, _ in a })
            do {
                try KeyFile.claim(path, for: agent.id.uuidString, owned: owned)
                try AgentKind.writeServiceKey(key, to: path)
                // Renamed since the last write: its old file holds a dead key and is still ours.
                if let old = agent.keyFile, old != path, !KeyFile.reserved.contains(old) { try? FileManager.default.removeItem(atPath: old) }
                update { config in if let i = config.agents.firstIndex(where: { $0.id == agent.id }) { config.agents[i].keyFile = path } }
                banner = "Wrote \(agent.name)'s key to \(path) (0600). The service reads it at startup."
            } catch { banner = "\(error)" }
            return
        }
        do { banner = try agent.kind.install(key: key) } catch { banner = "\(error)" }
    }

    func copy(_ text: String, _ note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        banner = note
    }
}

final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.withLock { if data.count < 4000 { data.append(chunk) } } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } }
}

// MARK: - Root + sidebar

struct RootView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 232)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                let copies = !model.otherCopies.isEmpty || (model.brokerError?.contains("took over") ?? false)
                VStack(spacing: 0) {
                    if copies { CopiesWarning() }
                    if let review = model.followReview { FollowBar(review: review) }
                    if let banner = model.banner { Banner(text: banner) }
                }
                .padding(.top, copies || model.followReview != nil || model.banner != nil ? 28 : 0)  // clears the title bar once
                Group {
                    switch model.section {
                    case .credentials: CredentialsView()
                    case .agents: AgentsView()
                    case .activity: ActivityView()
                    case .settings: SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.bg)
        }
        .harborColors()
        .id(model.config.settings.theme) // every view re-reads Theme
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.reload() }
        .onAppear {
            // Asked when the window is first open, not at login with nothing on screen to explain it.
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            model.offerNewMacSetup()
        }
        .sheet(isPresented: $model.addingCredential) { AddCredentialSheet().harborSheetStyle() }
        .sheet(isPresented: Binding(get: { model.transfer != nil }, set: { if !$0 { model.transfer = nil } })) {
            TransferSheet().harborSheetStyle()
        }
        .sheet(isPresented: Binding(get: { model.revealedKey != nil }, set: { if !$0 { model.revealedKey = nil } })) {
            KeySheet().harborSheetStyle()
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 10) {
                if let logo = Bundle.main.image(forResource: "logo") {
                    Image(nsImage: logo).resizable().accessibilityHidden(true).frame(width: 84, height: 84)
                        .shadow(color: Theme.accentGlow.opacity(0.35), radius: 18)
                }
                Text("Credential Harbor").font(.system(size: 17, weight: .bold, design: .rounded))
                StatusPill()
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 44)

            VStack(spacing: 4) {
                ForEach(Section.allCases) { section in
                    SidebarRow(section: section, count: count(section))
                }
            }

            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                Text("harbor CLI").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                Text(Wire.cliPath).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled)
            }
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 14)
        .background(
            LinearGradient(colors: [Theme.top.opacity(0.55), Theme.bg2, Theme.bg], startPoint: .top, endPoint: .bottom)
        )
    }

    func count(_ section: Section) -> Int? {
        switch section {
        case .credentials: model.approved.count
        case .agents: model.config.agents.count
        default: nil
        }
    }
}

struct StatusPill: View {
    @EnvironmentObject var model: Model
    var body: some View {
        let (label, color): (String, Color) =
            model.brokerError != nil ? ("Broker offline", Theme.danger)
            : model.config.settings.pauseAll ? ("Paused", Theme.danger) : ("Active", Theme.good)
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(color.opacity(0.18), in: Capsule())
    }
}

struct SidebarRow: View {
    @EnvironmentObject var model: Model
    let section: Section
    let count: Int?

    var body: some View {
        let selected = model.section == section
        Button { model.section = section } label: {
            HStack(spacing: 10) {
                Image(systemName: section.icon).frame(width: 18)
                Text(section.rawValue).fontWeight(selected ? .semibold : .regular)
                Spacer()
                if let count { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(selected ? Theme.onTint : Theme.text.opacity(0.85))
            .background(selected ? Theme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct Banner: View {
    @EnvironmentObject var model: Model
    let text: String
    var body: some View {
        HStack {
            Image(systemName: "info.circle.fill").foregroundStyle(Theme.accent)
            Text(text).font(.callout)
            Spacer()
            Button { model.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Dismiss").help("Dismiss")
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Theme.accent.opacity(0.12))
    }
}

/// Access changes on the followed Mac stay here until the owner has looked at them.
struct FollowBar: View {
    @EnvironmentObject var model: Model
    let review: SettingsReview
    var body: some View {
        HStack {
            Image(systemName: "laptopcomputer.and.arrow.down").foregroundStyle(Theme.accent)
            Text("\(review.lines.count) change\(review.lines.count == 1 ? "" : "s") from \(review.mac) waiting for your review").font(.callout)
            Spacer()
            Button("Review…") { model.transfer = .review(review) }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Theme.accent.opacity(0.12))
        .accessibilityElement(children: .contain)
    }
}

struct MacBackup: Identifiable, Hashable {
    let url: URL
    let date: Date?
    let isThisMac: Bool
    var id: URL { url }
    var mac: String { url.deletingPathExtension().lastPathComponent }
}

struct SettingsReview: Equatable {
    let mac: String           // or the file's name, for an imported file
    let lines: [String]
    let incoming: SettingsFile
    let followFile: String?   // set when this Mac can follow, or already follows, that backup
    let isFollowUpdate: Bool
}

enum Transfer: Equatable { case pick(newMac: Bool), review(SettingsReview) }

/// Restore, import, new-Mac setup and a followed Mac's changes share this sheet: choose a Mac, then see every change.
struct TransferSheet: View {
    @EnvironmentObject var model: Model
    @State private var chosen: MacBackup?
    @State private var backups: [MacBackup] = []
    @State private var follow = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.transfer {
            case .pick(let isNew): pick(isNew)
            case .review(let review): self.review(review)
            case nil: EmptyView()
            }
        }
        .padding(24).frame(width: 520)
    }

    @ViewBuilder private func pick(_ isNew: Bool) -> some View {
        Text(isNew ? "Set up from another Mac?" : "Restore from iCloud").font(.title2.bold())
        Text(isNew ? "Harbor found settings from your other Macs. Choose one to copy its agents, notes and preferences. Passwords and agent keys aren't in it."
                   : "Choose the Mac whose settings you want. You see every change before anything happens.")
            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        if backups.isEmpty {
            Text("No backups in iCloud Drive yet.").foregroundStyle(Theme.muted)
        } else {
            Picker("Mac", selection: $chosen) {
                ForEach(backups) { backup in
                    Text("\(backup.mac)\(backup.isThisMac ? " (this Mac)" : "")\(backup.date.map { ", \($0.formatted(.relative(presentation: .named)))" } ?? "")").tag(Optional(backup))
                }
            }
            .pickerStyle(.radioGroup).labelsHidden()
        }
        HStack {
            Spacer()
            Button(isNew ? "Set Up as New" : "Cancel") { isNew ? model.finishSetup() : (model.transfer = nil) }.keyboardShortcut(.cancelAction)
            Button("Continue") { if let chosen { model.openBackup(chosen) } }
                .buttonStyle(GoldButton()).keyboardShortcut(.defaultAction).disabled(chosen == nil)
        }
        .onAppear { backups = model.macBackups().filter { !isNew || !$0.isThisMac }; chosen = backups.first }
    }

    @ViewBuilder private func review(_ review: SettingsReview) -> some View {
        let stale = model.isStale(review)
        Text(review.isFollowUpdate ? "Changes from \(review.mac)" : review.lines.isEmpty ? "Already up to date" : "Import these changes?").font(.title2.bold())
        if review.lines.isEmpty {
            Text("This Mac already matches \(review.mac).").foregroundStyle(Theme.muted)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(review.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
            Text(review.isFollowUpdate ? "These change what agents can do, so nothing happens until you apply them."
                 : "Passwords and agent keys don't come with it: approve credentials and generate keys on this Mac. Linked apps stay off until you turn each one on.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        if !review.isFollowUpdate, review.followFile != nil {
            Toggle(isOn: $follow) {
                Text("Keep following \(review.mac)")
                Text("Its notes and preferences update here on their own. Anything that changes access waits for your review."
                     + (model.config.following.map { $0.file == review.followFile ? "" : " Replaces following \($0.mac)." } ?? ""))
            }
        }
        if stale {
            Label(model.current(review) == nil ? "\(review.mac) took these changes back. There is nothing to apply." : "This list is out of date: settings changed while it was open.",
                  systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if review.isFollowUpdate { Button("Skip These Changes") { model.decide(review, apply: false) }.disabled(stale || model.deciding) }
            Spacer()
            Button(review.isFollowUpdate ? "Later" : "Cancel") { model.transfer = nil }.keyboardShortcut(.cancelAction)
            if stale {
                let latest = model.current(review)
                Button(latest == nil ? "Close" : "Show Current Changes") { model.transfer = latest.map { .review($0) } }.buttonStyle(GoldButton())
            } else {
                Button(review.isFollowUpdate ? "Apply" : review.lines.isEmpty ? "Done" : "Import") {
                    if review.isFollowUpdate { model.decide(review, apply: true) } else { model.apply(review, follow: follow) }
                }
                .buttonStyle(GoldButton()).keyboardShortcut(.defaultAction).disabled(model.deciding)
            }
        }
    }
}

/// Shown while another Harbor copy runs: two brokers fight over the socket and agents may reach the wrong one.
struct CopiesWarning: View {
    @EnvironmentObject var model: Model
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.brokerError ?? "Another copy of Credential Harbor is running. Only one should run at a time.").font(.callout)
                ForEach(model.otherCopies, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled) }
                Text("If it starts at every login, remove it in System Settings → General → Login Items.").font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button("Quit Other Copies") { model.quitOtherCopies() }.buttonStyle(GoldButton(destructive: true))
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Theme.danger.opacity(0.12))
    }
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    var title: String?
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.headline) }
            if let subtitle { Text(.init(subtitle)).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }
}

/// Label on the left, switch pinned to the right edge of the card.
struct RightSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.accessibilityHidden(true)
            Spacer()
            // VoiceOver reads the switch's name from here. macOS reports a named SwiftUI switch as a "toggle button" with
            // only 0 or 1 and ignores a text value, so the hint says On or Off.
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch).labelsHidden()
                .accessibilityHint(configuration.isOn ? "On" : "Off")
        }
    }
}

/// Color is never the only sign: pass `label` wherever no text says the same thing beside it.
struct Dot: View {
    let color: Color
    var label: String?
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8).shadow(color: color.opacity(0.6), radius: 3)
            .accessibilityHidden(label == nil).accessibilityLabel(label ?? "").help(label ?? "")
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 26, weight: .bold, design: .rounded))
                Text(subtitle).font(.callout).foregroundStyle(Theme.muted)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 24).padding(.top, 40).padding(.bottom, 16)
    }
}

/// The one main action in view (or a destructive one). Everything else uses the standard Mac button.
struct GoldButton: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .foregroundStyle(destructive ? Theme.danger : Theme.onAccent)
            .background(destructive ? Theme.danger.opacity(0.15) : Theme.accent, in: RoundedRectangle(cornerRadius: 8))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
    }
}

/// A scrolling list of cards that answers the up and down arrows like any Mac list.
struct ArrowKeyList<ID: Hashable, Content: View>: View {
    let ids: [ID]
    @Binding var selection: ID?
    @ViewBuilder var content: Content
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content }
                .focusable().focused($focused).focusEffectDisabled()
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down, !ids.isEmpty else { return }
                    let now = selection.flatMap { ids.firstIndex(of: $0) } ?? (direction == .down ? -1 : ids.count)
                    let next = ids[min(max(now + (direction == .down ? 1 : -1), 0), ids.count - 1)]
                    selection = next
                    proxy.scrollTo(next)
                }
                .simultaneousGesture(TapGesture().onEnded { focused = true })
        }
    }
}

struct Placeholder: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(Theme.accent.opacity(0.6))
            Text(text).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }
}

func ago(_ date: Date?) -> String {
    guard let date else { return "never used" }
    return "used " + date.formatted(.relative(presentation: .named))
}

// MARK: - Credentials

struct CredentialsView: View {
    @EnvironmentObject var model: Model
    @State private var search = ""
    @State private var confirmLeftovers = false
    @FocusState private var searchFocused: Bool

    private func matches(_ fields: String...) -> Bool {
        search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PageHeader(title: "Credentials", subtitle: "Keychain items AIs can use") {
                    HStack(spacing: 8) {
                        Button { model.scanKeychain() } label: { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel("Scan Keychain").help("Scan your Keychain for items named AI-…")
                        Button { model.addingCredential = true } label: { Label("Add", systemImage: "plus").fixedSize() }.buttonStyle(GoldButton())
                    }
                }
                TextField("Search credentials", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onChange(of: model.wantsSearch, initial: true) { _, wanted in
                        if wanted { DispatchQueue.main.async { searchFocused = true; model.wantsSearch = false } }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 8)
                ArrowKeyList(ids: model.approved.filter { matches($0.alias, $0.username, model.meta($0.alias).note) }.map(\.alias), selection: $model.selectedCredential) {
                    VStack(spacing: 8) {
                        if !model.unmigrated.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Move \(model.unmigrated.count) credential\(model.unmigrated.count == 1 ? "" : "s") to Harbor's new keychain").font(.callout.weight(.semibold))
                                Text("This build is signed differently, so macOS asks once for each, then never again (even after updates). Until then they still work, with a prompt.")
                                    .font(.caption).foregroundStyle(Theme.muted)
                                Button(model.migrating ? "Moving…" : "Move Now") { model.migrateAll() }.buttonStyle(GoldButton()).disabled(model.migrating)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        }
                        if model.unmigrated.isEmpty && !model.leftovers.isEmpty && search.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(model.leftovers.count) old login-keychain cop\(model.leftovers.count == 1 ? "y" : "ies") left from before 1.6").font(.callout.weight(.semibold))
                                Text("Kept for rolling back. Every credential already has its new copy, so these are only extra copies an older Harbor build could read.")
                                    .font(.caption).foregroundStyle(Theme.muted)
                                Button("Remove Old Copies") { confirmLeftovers = true }
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.bg2, in: RoundedRectangle(cornerRadius: 12))
                        }
                        if model.approved.isEmpty { Text("Nothing approved yet.").foregroundStyle(Theme.muted).padding() }
                        let shown = model.approved.filter { matches($0.alias, $0.username, model.meta($0.alias).note) }
                        if !model.approved.isEmpty && shown.isEmpty { Text("No credentials match “\(search)”.").foregroundStyle(Theme.muted).padding() }
                        ForEach(shown) { entry in CredentialCard(entry: entry).id(entry.alias) }
                        let found = model.candidates.filter { matches($0.alias, $0.username, $0.source) }
                        if !found.isEmpty {
                            HStack {
                                Text("FOUND IN YOUR KEYCHAIN").font(.caption.weight(.bold)).foregroundStyle(Theme.muted)
                                Spacer()
                                Button("Rescan") { model.reload() }.buttonStyle(.plain).font(.caption).foregroundStyle(Theme.accent)
                            }
                            .padding(.top, 14)
                            ForEach(found) { item in CandidateRow(item: item) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
            }
            .frame(width: 340)
            Rectangle().fill(Theme.line).frame(width: 1)
            if let alias = model.selectedCredential, let entry = model.approved.first(where: { $0.alias == alias }) {
                CredentialDetail(entry: entry).id(alias)
            } else {
                Placeholder(icon: "key.horizontal", text: "Select a credential, or add one.\nName Keychain items AI-Something to have them show up here.")
            }
        }
        .confirmationDialog("Remove \(model.leftovers.count) old login-keychain copies? Rolling back to Harbor 1.5 would then need the secrets entered again.", isPresented: $confirmLeftovers) {
            Button("Remove", role: .destructive) { model.removeLeftovers() }
        }
    }
}

struct CredentialCard: View {
    @EnvironmentObject var model: Model
    let entry: VaultEntry

    var body: some View {
        let meta = model.meta(entry.alias)
        let selected = model.selectedCredential == entry.alias
        let users = model.config.agents.filter { $0.allowed.contains(entry.alias) }.count
        Button { model.selectedCredential = entry.alias } label: {
            HStack(spacing: 12) {
                Image(systemName: "key.fill").font(.system(size: 14)).foregroundStyle(Theme.onAccent)
                    .frame(width: 32, height: 32).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.alias).font(.system(.body, design: .monospaced).weight(.semibold))
                    Text(meta.note.isEmpty ? (entry.username.isEmpty ? "password only" : entry.username) : meta.note)
                        .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    if let health = meta.health {
                        Image(systemName: health.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.caption)
                            .foregroundStyle(health.ok ? Theme.good : Theme.danger)
                            .accessibilityLabel(health.ok ? "Health check passed" : "Health check failed").help(health.ok ? "Health check passed" : "Health check failed")
                    }
                    HStack(spacing: 4) {
                        if entry.synced { Image(systemName: "icloud").help("Syncs through iCloud Keychain") }
                        Text("\(users) agent\(users == 1 ? "" : "s")")
                    }
                    .font(.caption2).foregroundStyle(Theme.muted)
                }
            }
            .padding(12)
            .background(selected ? Theme.accent.opacity(0.14) : Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Theme.accent.opacity(0.6) : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { Button("Copy Name") { model.copy(entry.alias, "Copied \(entry.alias).") } }
    }
}

struct CandidateRow: View {
    @EnvironmentObject var model: Model
    let item: Candidate
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.alias).font(.system(.callout, design: .monospaced))
                Text(item.username.isEmpty ? item.source : "\(item.source) · \(item.username)").font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            Button("Approve") { model.approve(item) }
        }
        .padding(12)
        .background(Theme.bg2, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4])))
    }
}

struct CredentialDetail: View {
    @EnvironmentObject var model: Model
    let entry: VaultEntry
    @State private var confirmRevoke = false
    @State private var editing = false
    @State private var pendingExample: HealthExample?

    var body: some View {
        let meta = model.meta(entry.alias)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: "key.fill").font(.system(size: 22)).foregroundStyle(Theme.onAccent)
                        .frame(width: 52, height: 52)
                        .background(LinearGradient(colors: [Theme.accentGlow, Theme.accent], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(entry.alias).font(.system(size: 24, weight: .bold, design: .monospaced)).textSelection(.enabled)
                            Button { model.copy(entry.alias, "Copied \(entry.alias).") } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless).accessibilityLabel("Copy name").help("Copy the name to give an AI")
                        }
                        Text("\(entry.username.isEmpty ? "No username" : "User \(entry.username)") · \(ago(meta.lastUsed))\(meta.replaced.map { " · secret changed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")\(meta.renamed.map { " · username changed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")")
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button { editing = true } label: { Label("Edit", systemImage: "pencil") }
                        .help("Change the username or secret (rotate a password or API key)")
                }
                .padding(.top, 40)

                Card(title: "Note for AIs", subtitle: "Shown in `harbor list`, so agents pick the right credential without asking you.") {
                    MultilineField(placeholder: "e.g. sudo on build-server (ssh build) as admin", text: model.binding(alias: entry.alias, \.note))
                }

                Card(title: "Agents that can use it", subtitle: "Unticked agents get “not allowed” from harbor.") {
                    ForEach(model.config.agents) { agent in
                        Toggle(isOn: model.allows(agent.id, entry.alias)) {
                            HStack { Avatar(name: agent.name, size: 22); Text(agent.name) }
                        }
                        .toggleStyle(RightSwitch())
                    }
                }

                Card(title: "Health check", subtitle: "A shell command run as you, daily and on demand. The password is on stdin, in $HARBOR_PASSWORD (and $HARBOR_USER), and answers ssh/sudo -A prompts.") {
                    TextField("Host", text: model.binding(alias: entry.alias, \.hostText), prompt: Text("optional: build.example.com, used as $HARBOR_HOST"))
                        .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    MultilineField(placeholder: #"e.g. ssh build 'sudo -S -p "" true'"#, text: model.binding(alias: entry.alias, \.test), monospaced: true)
                    HStack(spacing: 10) {
                        Button { model.runTest(entry.alias) } label: {
                            if model.testing.contains(entry.alias) { ProgressView().controlSize(.small) } else { Label("Run Test", systemImage: "play.fill") }
                        }
                        .disabled(meta.test.isEmpty || model.testing.contains(entry.alias))
                        if let health = meta.health {
                            Dot(color: health.ok ? Theme.good : Theme.danger)
                            Text("\(health.ok ? "Passed" : "Failed") \(health.date.formatted(.relative(presentation: .named)))")
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Menu {
                            ForEach(HealthExample.all) { example in
                                Button(example.title) {
                                    if meta.test.isEmpty { model.binding(alias: entry.alias, \.test).wrappedValue = example.command } else { pendingExample = example }
                                }
                            }
                        } label: { Label("Examples", systemImage: "list.bullet.rectangle") }
                        .fixedSize()
                        .help("Fill in a ready-made check. Put the server in Host; it reaches the command as $HARBOR_HOST.")
                    }
                    if let output = meta.health?.output, !output.isEmpty {
                        Text(output).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                            .lineLimit(6).textSelection(.enabled)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                Card(title: "Lock to scripts", subtitle: "Optional. When scripts are listed, only they can use \(entry.alias), run with `harbor script <file>`; plain `harbor run` is refused. A script edited after approval is refused until you approve it again.") {
                    ForEach((meta.scripts ?? [:]).keys.sorted(), id: \.self) { path in
                        let current = Store.fileHash(path)
                        HStack(spacing: 8) {
                            Dot(color: current == meta.scripts?[path] ? Theme.good : Theme.danger, label: current == meta.scripts?[path] ? "Approved" : nil)
                            Text(path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer()
                            if current == nil { Text("missing").foregroundStyle(Theme.danger) }
                            else if current != meta.scripts?[path] {
                                Text("changed").foregroundStyle(Theme.danger)
                                Button("Approve New Version") { model.approveScript(entry.alias, path: path) }
                            }
                            Button { model.removeScript(entry.alias, path: path) } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.borderless).accessibilityLabel("Remove script").help("Remove this script")
                        }
                    }
                    Button { model.chooseScript(for: entry.alias) } label: { Label("Add Script…", systemImage: "plus") }
                }

                if Vault.modern {
                    Card(title: "iCloud Keychain", subtitle: "Syncs the secret to your other Macs on this Apple Account that run Harbor; only Harbor can read it. Agent access stays per Mac. Replacing or revoking it changes every Mac.") {
                        Toggle("Sync with iCloud Keychain", isOn: Binding(get: { entry.synced }, set: { model.setSynced(entry, $0) }))
                            .toggleStyle(RightSwitch())
                    }
                }

                Card(title: "Revoke", subtitle: entry.synced ? "Removes Harbor's copy here and on every Mac it syncs to. Every agent loses access immediately; the original Keychain item stays." : "Removes Harbor's copy. Every agent loses access immediately; the original Keychain item stays.") {
                    Button("Revoke \(entry.alias)") { confirmRevoke = true }.buttonStyle(GoldButton(destructive: true))
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .confirmationDialog("Replace the current health check with “\(pendingExample?.title ?? "")”?", isPresented: Binding(get: { pendingExample != nil }, set: { if !$0 { pendingExample = nil } })) {
            Button("Replace") { if let example = pendingExample { model.binding(alias: entry.alias, \.test).wrappedValue = example.command }; pendingExample = nil }
        }
        .sheet(isPresented: $editing) { EditCredentialSheet(entry: entry).harborSheetStyle() }
        .confirmationDialog("Revoke \(entry.alias) for all agents?", isPresented: $confirmRevoke) {
            Button("Revoke", role: .destructive) { model.revoke(entry.alias) }
        } message: { Text("Every agent loses access immediately\(entry.synced ? ", here and on every Mac it syncs to" : ""). You can't undo this; you'd add the credential again.") }
    }
}

struct AddCredentialSheet: View {
    @EnvironmentObject var model: Model
    @State private var alias = "AI-"
    @State private var username = ""
    @State private var note = ""
    @State private var secret = ""
    @State private var test = ""
    @State private var host = ""
    @State private var synced = false   // test6 F4: the default, shown before Save

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a credential").font(.title2.bold())
            Text("Stored in your keychain, readable only by Credential Harbor. AIs refer to it as {{\(alias)}}.")
                .font(.callout).foregroundStyle(Theme.muted)
            Form {
                TextField("Name", text: $alias, prompt: Text("AI-Server"))
                if !Vault.isValidAlias(alias) && alias.count > 3 {
                    Text("Starts with AI-, then letters, numbers, - or _ only (no dots or spaces).")
                        .font(.caption).foregroundStyle(Theme.danger)
                }
                TextField("Username", text: $username, prompt: Text("optional"))
                SecureField("Secret", text: $secret, prompt: Text("password, API key or token"))
                LabeledContent("Note for AIs") { MultilineField(placeholder: "what it's for, which host", text: $note) }
                LabeledContent("Health check") {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Host", text: $host, prompt: Text("optional: build.example.com, used as $HARBOR_HOST"))
                            .font(.system(size: 12, design: .monospaced))
                        MultilineField(placeholder: #"optional, e.g. ssh build 'sudo -S -p "" true'"#, text: $test, monospaced: true)
                        Text("Run as you, daily and from the credential's page (Run Test, after saving). Examples are there too.")
                            .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                LabeledContent("Sync") {
                    if Vault.modern {
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("Use iCloud Keychain", isOn: $synced).toggleStyle(RightSwitch())
                            Text(synced ? "Your other Macs running Harbor get it too." : "This Mac only (default).").font(.caption).foregroundStyle(Theme.muted)
                        }
                    } else {
                        Text("This Mac only. iCloud Keychain sync needs the Developer ID build.").foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { model.addingCredential = false }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.add(alias: alias, username: username, note: note, secret: secret, test: test, host: host, synced: synced && Vault.modern)
                    model.addingCredential = false
                }
                .buttonStyle(GoldButton())
                .keyboardShortcut(.defaultAction)
                .disabled(!Vault.isValidAlias(alias) || secret.isEmpty)
            }
        }
        .padding(24).frame(width: 540)
    }
}

/// Changes the username and/or the secret in place. Name, note, agent ticks and sync stay as they are.
struct EditCredentialSheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    let entry: VaultEntry
    @State private var username = ""
    @State private var secret = ""
    @State private var retest = true

    var body: some View {
        let hasTest = !model.meta(entry.alias).test.isEmpty
        let changed = username != entry.username || !secret.isEmpty
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit \(entry.alias)").font(.title2.bold())
            Text("Agents use the new values from their next request.\(entry.synced ? " This credential syncs through iCloud Keychain, so the change reaches every Mac." : "")")
                .font(.callout).foregroundStyle(Theme.muted)
            Form {
                TextField("Username", text: $username, prompt: Text("optional"))
                SecureField("New secret", text: $secret, prompt: Text("leave empty to keep the current one"))
                if hasTest { Toggle("Run the health check after saving", isOn: $retest) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.edit(entry, username: username, secret: secret.isEmpty ? nil : secret, retest: hasTest && retest)
                    dismiss()
                }
                .buttonStyle(GoldButton())
                .keyboardShortcut(.defaultAction)
                .disabled(!changed)
            }
        }
        .padding(24).frame(width: 460)
        .onAppear { username = entry.username }
    }
}

/// Ready-made health checks for the Examples menu. The server comes from the Host field as $HARBOR_HOST.
struct HealthExample: Identifiable, Hashable {
    let title: String
    let command: String
    var id: String { title }

    static let all = [
        HealthExample(title: "SSH login", command: #"ssh -o ConnectTimeout=10 "$HARBOR_USER@$HARBOR_HOST" true"#),
        HealthExample(title: "SSH + sudo", command: #"ssh -o ConnectTimeout=10 "$HARBOR_USER@$HARBOR_HOST" 'sudo -S -p "" true'"#),
        HealthExample(title: "Mac account password (this Mac)", command: #"dscl . -authonly "$HARBOR_USER" "$HARBOR_PASSWORD""#),
        HealthExample(title: "Web login (basic auth)", command: #"curl -fsS -o /dev/null -u "$HARBOR_USER:$HARBOR_PASSWORD" "https://$HARBOR_HOST/api""#),
        HealthExample(title: "API token (Bearer)", command: #"curl -fsS -o /dev/null -H "Authorization: Bearer $HARBOR_PASSWORD" "https://$HARBOR_HOST/api/me""#),
        HealthExample(title: "OAuth client ID + secret (e.g. Jamf Pro)", command: """
            curl -fsS -o /dev/null --request POST \\
              --url "https://$HARBOR_HOST/api/oauth/token" \\
              --header 'Content-Type: application/x-www-form-urlencoded' \\
              --data 'grant_type=client_credentials' \\
              --data-urlencode "client_id=$HARBOR_USER" \\
              --data-urlencode "client_secret=$HARBOR_PASSWORD"
            """),
        HealthExample(title: "GitHub token", command: #"curl -fsS -o /dev/null -H "Authorization: Bearer $HARBOR_PASSWORD" https://api.github.com/user"#),
        HealthExample(title: "Docker registry (logs out again)", command: #"printf %s "$HARBOR_PASSWORD" | docker login "$HARBOR_HOST" -u "$HARBOR_USER" --password-stdin && docker logout "$HARBOR_HOST""#),
        HealthExample(title: "PostgreSQL", command: #"PGPASSWORD="$HARBOR_PASSWORD" psql -h "$HARBOR_HOST" -U "$HARBOR_USER" -d postgres -c 'select 1'"#),
    ]
}

// MARK: - Agents

struct Avatar: View {
    let name: String
    var size: CGFloat = 34
    var body: some View {
        Text(String(name.prefix(1)).uppercased()).accessibilityHidden(true)
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
            .foregroundStyle(Theme.onAccent)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [Theme.accentGlow, Theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
    }
}

struct AgentsView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PageHeader(title: "Agents", subtitle: "Who can call harbor, and with what") {
                    Button { model.addAgent() } label: { Label("Add", systemImage: "plus") }.buttonStyle(GoldButton())
                }
                ArrowKeyList(ids: model.config.agents.map(\.id), selection: $model.selectedAgent) {
                    VStack(spacing: 8) { ForEach(model.config.agents) { agent in AgentCard(agent: agent).id(agent.id) } }
                        .padding(.horizontal, 16).padding(.bottom, 16)
                }
            }
            .frame(width: 340)
            Rectangle().fill(Theme.line).frame(width: 1)
            if let agent = model.agent(model.selectedAgent) {
                AgentDetail(agentID: agent.id).id(agent.id)
            } else {
                Placeholder(icon: "person.2", text: "Select an agent.")
            }
        }
    }
}

struct AgentCard: View {
    @EnvironmentObject var model: Model
    let agent: Agent

    var body: some View {
        let selected = model.selectedAgent == agent.id
        let access = agent.access
        let (status, color): (String, Color) = (access.status, access.tone == .good ? Theme.good : access.tone == .danger ? Theme.danger : Theme.muted)
        Button { model.selectedAgent = agent.id } label: {
            HStack(spacing: 12) {
                Avatar(name: agent.name)
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.name).font(.body.weight(.semibold))
                    Text("\(agent.kind.rawValue) · \(ago(agent.lastUsed))").font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                HStack(spacing: 6) { Dot(color: color); Text(status).font(.caption).foregroundStyle(Theme.muted) }
            }
            .padding(12)
            .background(selected ? Theme.accent.opacity(0.14) : Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Theme.accent.opacity(0.6) : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct AgentDetail: View {
    @EnvironmentObject var model: Model
    let agentID: UUID
    @State private var confirmRemove = false

    var body: some View {
        // The agent can vanish mid-update (removed); render nothing rather than crash.
        if let agent = model.agent(agentID) { detail(agent) }
    }

    private func detail(_ agent: Agent) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Avatar(name: agent.name, size: 52)
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Name", text: model.binding(agent: agentID, \.name))
                            .font(.system(size: 22, weight: .bold, design: .rounded)).textFieldStyle(.plain)
                        Picker("Type", selection: model.binding(agent: agentID, \.kind)) {
                            ForEach(AgentKind.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().frame(width: 140, alignment: .leading)
                    }
                    Spacer()
                    Toggle("Paused", isOn: model.binding(agent: agentID, \.paused)).toggleStyle(.switch)
                }
                .padding(.top, 40)

                Card(title: "Agent key", subtitle: "Optional when a linked app is set (below). Goes in the agent's environment as HARBOR_AGENT_KEY, never in a prompt or memory. Harbor keeps only a hash, so a lost key is replaced, not shown again.") {
                    HStack(spacing: 10) {
                        Image(systemName: agent.keyHash != nil ? "checkmark.seal.fill" : agent.links.isEmpty ? "key.slash" : "link")
                            .foregroundStyle(agent.keyHash != nil || !agent.links.isEmpty ? Theme.good : Theme.muted)
                        Text(agent.access.keyLine)  // test6 F5: a linked app needs no key
                        Spacer()
                        Button(agent.keyHash == nil ? "Generate Key" : "Replace Key") { model.generateKey(agentID) }
                    }
                }

                Card(title: "Linked apps", subtitle: "For tools Harbor can't give a key to (e.g. desktop agent apps, Cursor). harbor calls launched from a linked app or folder count as \(agent.name), no key needed. Harbor checks this with macOS, so the caller can't fake it.") {
                    if agent.links.isEmpty && (agent.restoredLinks ?? []).isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "app.dashed").foregroundStyle(Theme.muted)
                            Text("Nothing linked").foregroundStyle(Theme.muted)
                        }
                    }
                    ForEach(agent.links, id: \.self) { link in
                        HStack(spacing: 10) {
                            Image(systemName: link.hasSuffix(".app") ? "app.badge.checkmark.fill" : "folder.fill.badge.gearshape")
                                .foregroundStyle(Theme.good)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(URL(fileURLWithPath: link).lastPathComponent)
                                Text(link.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption2).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Button("Unlink") { model.unlink(agentID, link) }
                        }
                    }
                    ForEach(agent.restoredLinks ?? [], id: \.self) { link in
                        HStack(spacing: 10) {
                            Image(systemName: "app.dashed").foregroundStyle(Theme.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(URL(fileURLWithPath: link).lastPathComponent.replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards]))
                                    Text("Not turned on").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                                        .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.muted.opacity(0.18), in: Capsule())
                                }
                                Text("Added from a backup. Make sure this is the right app on this Mac, then turn it on.")
                                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                                Text(link.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption2).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Button("Turn On") { model.turnOnRestoredLink(agentID, link) }
                                .help("Check this is the app you mean on this Mac: harbor calls launched from it will count as \(agent.name), no key needed.")
                            Button("Remove") { model.removeRestoredLink(agentID, link) }
                        }
                    }
                    HStack { Spacer(); Button("Link App or Folder…") { model.linkApp(agentID) } }
                }

                Card(title: "Credentials it can use", subtitle: model.approved.isEmpty ? "No credentials approved yet. Add them under Credentials." : nil) {
                    ForEach(model.approved) { entry in
                        Toggle(isOn: model.allows(agentID, entry.alias)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.alias).font(.system(.body, design: .monospaced))
                                if !model.meta(entry.alias).note.isEmpty { Text(model.meta(entry.alias).note).font(.caption).foregroundStyle(Theme.muted) }
                            }
                        }
                        .toggleStyle(RightSwitch())
                    }
                }

                Card(title: "Recent activity") {
                    let mine = model.events.filter { $0.agentID == agent.id }.suffix(5).reversed() // by ID: a new agent with a reused name starts clean
                    if mine.isEmpty { Text("Nothing yet.").foregroundStyle(Theme.muted) }
                    ForEach(Array(mine)) { EventRow(event: $0, compact: true) }
                }

                Card(title: "Remove agent", subtitle: "Its key stops working immediately.") {
                    Button("Remove \(agent.name)") { confirmRemove = true }.buttonStyle(GoldButton(destructive: true))
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .confirmationDialog("Remove \(agent.name)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeAgent(agentID) }
        } message: { Text("Its key stops working immediately. You can't undo this; you'd add the agent again and give it a new key.") }
    }
}

struct KeySheet: View {
    @EnvironmentObject var model: Model

    var body: some View {
        if let (agent, key) = model.revealedKey {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Avatar(name: agent.name, size: 40)
                    VStack(alignment: .leading) {
                        Text("Connect \(agent.name)").font(.title2.bold())
                        Text("Two steps. Harbor shows this key only now.").foregroundStyle(Theme.muted)
                    }
                }

                Step(number: 1, title: "Give \(agent.name) its key", detail: agent.kind.configFile == nil
                     ? "Put this in \(agent.name)'s environment. The key goes in config, never in a prompt."
                     : "Harbor writes the key into \(agent.kind.rawValue)'s config for you, so it never passes through a chat.") {
                    if agent.kind.configFile != nil || agent.kind == .other {
                        Button(agent.kind == .hermes || agent.kind == .other ? "Write Key File" : "Add Key to \(agent.kind.rawValue) Config") { model.install(agent: agent, key: key) }.buttonStyle(GoldButton())
                    }
                    Text(agent.kind.setup(key: key)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Button(agent.kind.configFile == nil ? "Copy Setup" : "Copy Setup (Manual)") { model.copy(agent.kind.setup(key: key), "Copied setup for \(agent.name).") }
                        Button("Copy Key Only") { model.copy(key, "Copied \(agent.name)'s key.") }
                    }
                }

                Step(number: 2, title: "Tell \(agent.name) to use Harbor", detail: "Paste into its system prompt, AGENTS.md or CLAUDE.md. Contains no key; the same text works for every agent.") {
                    Button("Copy AI Instructions") { model.copy(aiInstructions, "Copied AI instructions.") }
                }

                DisclosureGroup("Agent can't edit its own config?") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("A one-message prompt that tells the agent to store the key in its own environment, then use Harbor. The key will be in that chat's history, so prefer step 1 when you can.")
                            .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        Button("Copy Self-Setup Prompt (Contains Key)") { model.copy(selfSetupPrompt(key: key), "Copied self-setup prompt for \(agent.name). It contains the key.") }
                    }
                    .padding(.top, 6)
                }
                .font(.callout)

                HStack {
                    if let banner = model.banner { Text(banner).font(.caption).foregroundStyle(Theme.muted).lineLimit(3) }
                    Spacer()
                    Button("Done") { model.revealedKey = nil }.buttonStyle(GoldButton()).keyboardShortcut(.defaultAction)
                }
            }
            .padding(24).frame(width: 600)
        }
    }
}

struct Step<Content: View>: View {
    let number: Int
    let title: String
    let detail: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Theme.onAccent)
                .frame(width: 24, height: 24).background(Theme.accent, in: Circle())
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                content
            }
        }
    }
}

func selfSetupPrompt(key: String) -> String {
    """
    One-time setup for Credential Harbor. Store this agent key so it is set as the environment variable \
    HARBOR_AGENT_KEY for every shell command you run (your tool's env/config file, not a memory note, chat \
    summary or repository): \(key)
    Then run `harbor doctor` and show me its output. From now on:

    \(aiInstructions)
    """
}

// MARK: - Activity

/// A text box for notes and health checks: Return adds a line, long lines wrap, and the box grows with its text
/// up to about 12 lines, then scrolls. The hidden Text under the editor sets the height (and shows the placeholder).
struct MultilineField: View {
    let placeholder: String
    @Binding var text: String
    var monospaced = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(text.isEmpty ? placeholder : text + " ")
                .foregroundStyle(text.isEmpty ? Theme.muted : .clear)
                .padding(.horizontal, 5).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                .allowsHitTesting(false)
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .padding(.vertical, 8)
        }
        .font(monospaced ? .system(.body, design: .monospaced) : .body)
        .frame(maxHeight: 240)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
    }
}

struct EventRow: View {
    let event: Event
    var compact = false
    var body: some View {
        let color = event.ok == nil ? Theme.accent : event.ok! ? Theme.good : Theme.danger
        HStack(alignment: .top, spacing: 10) {
            Dot(color: color, label: event.ok == nil ? "Running" : event.ok! ? "Allowed" : "Failed or refused").padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if !compact { Text(event.agent).fontWeight(.semibold) }
                    ForEach(event.aliases, id: \.self) { alias in
                        Text(alias).font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.15), in: Capsule()).foregroundStyle(Theme.onTint)
                    }
                    if event.user != NSUserName() && event.user != "?" { Text("as \(event.user)").font(.caption).foregroundStyle(Theme.muted) }
                    Spacer()
                    Text(event.date.formatted(date: compact ? .omitted : .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.muted)
                }
                if !event.command.isEmpty {
                    Text("$ " + event.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text.opacity(0.8)).lineLimit(2)
                }
                Text(event.result).font(.caption).foregroundStyle(event.ok == false ? Theme.danger.opacity(0.95) : Theme.muted)
            }
        }
        .padding(.vertical, 4)
    }
}

struct ActivityView: View {
    @EnvironmentObject var model: Model
    @State private var filter = "All agents"

    var body: some View {
        let names = ["All agents"] + model.config.agents.map(\.name) + ["Unknown"]
        let shown = model.events.reversed().filter { filter == "All agents" || $0.agent == filter }
        VStack(spacing: 0) {
            PageHeader(title: "Activity", subtitle: ActivityText.audited) {
                HStack {
                    Picker("Show", selection: $filter) { ForEach(names, id: \.self) { Text($0) } }.labelsHidden().frame(width: 150)
                    let agent: String? = filter == "All agents" ? nil : filter
                    if let agent {
                        Menu {
                            Button("Export \(ExportScope(agent: agent, count: shown.count, total: model.events.count).label)…") { model.exportLog(agent: agent) }
                            Button("Export All \(model.events.count) Events…") { model.exportLog() }
                        } label: { Label("Export", systemImage: "square.and.arrow.up") }
                        .frame(width: 110)
                    } else {
                        Button { model.exportLog() } label: { Label("Export All \(model.events.count)…", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            if shown.isEmpty {
                Placeholder(icon: "waveform.path.ecg", text: "No activity yet.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(shown)) { event in
                            EventRow(event: event).padding(.horizontal, 16)
                            Rectangle().fill(Theme.line).frame(height: 1)
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 24).padding(.bottom, 24)
                }
            }
        }
    }
}

// MARK: - Settings

struct ThemeSwatch: View {
    let name: ThemeName
    @Binding var selected: ThemeName

    var body: some View {
        let palette = name.palette
        let isOn = selected == name
        Button { selected = name } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(LinearGradient(colors: [palette.top, palette.bg2, palette.bg], startPoint: .top, endPoint: .bottom))
                    HStack(spacing: 4) {
                        Circle().fill(palette.accent).frame(width: 12, height: 12)
                        RoundedRectangle(cornerRadius: 3).fill(palette.card).frame(width: 26, height: 12)
                    }
                    .padding(8)
                }
                .frame(width: 96, height: 60)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(isOn ? Theme.accent : Theme.line, lineWidth: isOn ? 2 : 1))
                Text(name.rawValue).font(.caption.weight(isOn ? .semibold : .regular))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name.rawValue) theme").accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let settings = Binding(get: { model.config.settings }, set: { value in model.update { $0.settings = value } })
        VStack(spacing: 0) {
            PageHeader(title: "Settings", subtitle: versionLabel(Bundle.main.infoDictionary)) { EmptyView() }
            ScrollView {
                VStack(spacing: 14) {
                    Card(title: "Theme") {
                        HStack(spacing: 12) {
                            ForEach(ThemeName.allCases) { name in ThemeSwatch(name: name, selected: settings.theme) }
                        }
                    }
                    Card(title: "Pause all", subtitle: "Every harbor call is denied until you switch this back. Nothing is revoked.") {
                        Toggle(isOn: settings.pauseAll) {
                            Text("Pause all agents")
                                .foregroundStyle(model.config.settings.pauseAll ? Theme.danger : Theme.text)
                        }
                        .toggleStyle(RightSwitch())
                    }
                    Card(title: "Notifications") {
                        Picker("Notify me", selection: settings.notify) {
                            ForEach(NotifyLevel.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    Card(title: "Launch at login", subtitle: "harbor only works while the app is running, so keep it on for overnight work.") {
                        Toggle("Start Credential Harbor in the menu bar at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                            .toggleStyle(RightSwitch())
                    }
                    Card(title: "Activity log") {
                        HStack {
                            Picker("Keep activity for", selection: settings.retentionDays) {
                                ForEach([7, 30, 90, 365], id: \.self) { Text("\($0) days").tag($0) }
                            }
                            .frame(width: 260, alignment: .leading)
                            Spacer()
                            Button { model.exportLog() } label: { Label("Export All \(model.events.count) Events…", systemImage: "square.and.arrow.up") }
                        }
                    }
                    Card(title: "Log export", subtitle: "Also sends the same events as Activity to a log server: \(ActivityText.audited) Events hold agent, credential names, command, result, user and time. Loki and webhook events wait on disk while the server is down. Every event also goes to the macOS log (Console, subsystem com.devgtsolution.credentialharbor).") {
                        // 1.7: a new kind starts blank; the old URL and its "Sent …" line don't carry over.
                        Picker("Send to", selection: Binding(get: { model.config.settings.exportKind }, set: { kind in
                            guard kind != model.config.settings.exportKind else { return }
                            model.update { $0.settings.exportKind = kind; $0.settings.exportTarget = ""; $0.settings.exportCredential = "" }
                            model.exportStatus = ""
                        })) { ForEach(ExportKind.allCases) { Text($0.rawValue).tag($0) } }
                            .pickerStyle(.segmented)
                        if model.config.settings.exportKind != .off {
                            TextField(model.config.settings.exportKind == .syslog ? "host:port" : "URL", text: settings.exportTarget,
                                      prompt: Text(model.config.settings.exportKind == .loki ? "https://loki.lan:3100/loki/api/v1/push" : model.config.settings.exportKind == .syslog ? "syslog.lan:514" : "https://logs.lan/harbor"))
                                .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                            if model.config.settings.exportKind != .syslog {
                                Picker("Sign in with", selection: settings.exportCredential) {
                                    Text("No sign-in").tag("")
                                    ForEach(model.approved.map(\.alias), id: \.self) { Text($0).tag($0) }
                                }
                                .frame(width: 360, alignment: .leading)
                            }
                            HStack {
                                Button("Send Test Event") { Exporter.shared.sendTest(model.config.settings) }
                                Text(model.exportStatus).font(.caption).foregroundStyle(Theme.muted).lineLimit(3)
                                Spacer()
                            }
                        }
                    }
                    Card(title: "iCloud backup", subtitle: "Saves agents, which credentials each may use, notes, settings and log export to iCloud Drive/Credential Harbor/Backups a few seconds after each change, one file per Mac. Passwords, agent keys and activity are never in it. This switch belongs to this Mac: restoring or following never changes it.") {
                        Toggle(isOn: settings.iCloudBackup) { Text("Back up automatically") }
                            .toggleStyle(RightSwitch())
                        HStack {
                            Text(model.backupStatus).font(.caption).foregroundStyle(Theme.muted).lineLimit(3)
                            Spacer()
                            Button { model.restoreFromICloud() } label: { Label("Restore from iCloud…", systemImage: "icloud.and.arrow.down") }
                        }
                        if let following = model.config.following {
                            Divider()
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Following: \(following.mac)")
                                    Text(model.followStatus).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if let review = model.followReview { Button("Review…") { model.transfer = .review(review) } }
                                Button("Stop Following") { model.stopFollowing() }
                            }
                        }
                    }
                    Card(title: "Move to another Mac", subtitle: "Export your agents, which credentials each may use, notes and settings, e.g. to iCloud Drive, and import them on your other Mac. Passwords and agent keys stay on each Mac.") {
                        HStack {
                            Button { model.exportSettings() } label: { Label("Export Settings…", systemImage: "square.and.arrow.up") }
                            Button { model.importSettings() } label: { Label("Import Settings…", systemImage: "square.and.arrow.down") }
                            Spacer()
                        }
                    }
                    Card(title: "Containers (Docker)", subtitle: "Lets agents in Docker containers (e.g. Hermes) reach Harbor at host.docker.internal:\(Wire.tcpPort). Listens on 127.0.0.1 only, so other machines can't connect. Container callers always need an agent key, because Harbor can't see their apps.") {
                        Toggle(isOn: settings.allowTCP) {
                            Text("Let containers connect")
                        }
                        .toggleStyle(RightSwitch())
                        Text("In the container: mount /Users/Shared/CredentialHarbor/bin, set HARBOR_AGENT_KEY, and run harbor-container (Python 3, same commands as harbor).")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled)
                    }
                    Card(title: "Set up AIs", subtitle: "Each agent needs its key (Agents → Generate Key) plus these instructions in its prompt or AGENTS.md. The instructions are the same for every AI and contain no secrets.") {
                        HStack {
                            Button("Copy AI Instructions") { model.copy(aiInstructions, "Copied AI instructions.") }
                            Spacer()
                        }
                        Text("CLI \(Wire.cliPath)\nSocket \(Wire.socketPath)\nOther local users (e.g. a service account): add /Users/Shared/CredentialHarbor/bin to PATH.")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled)
                        if let error = model.brokerError { Text(error).foregroundStyle(Theme.danger) }
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
    }
}
