import Foundation
import HarborCore

// Pure-logic checks; Keychain and process paths are covered by the end-to-end run in README.
func check(_ condition: Bool, _ name: String) { if !condition { print("FAIL \(name)"); exit(1) }; print("ok   \(name)") }

let spec = try RunSpec.parse(["--env", "TF_VAR_x={{AI-Cloud}}", "--askpass", "AI-Server", "--", "curl", "-u", "{{AI-Pf.user}}:{{AI-Pf}}", "url"])
check(spec.command == ["curl", "-u", "{{AI-Pf.user}}:{{AI-Pf}}", "url"], "command after --")
check(spec.aliases == ["AI-Cloud", "AI-Pf", "AI-Server"], "aliases from env, askpass and args")
check(try RunSpec.parse(["ssh", "host", "--env"]).command == ["ssh", "host", "--env"], "options stop at first command word")
check((try? RunSpec.parse(["--env", "x"])) == nil, "malformed --env rejected")
check((try? RunSpec.parse(["--askpass", "Bad"])) == nil, "non AI- alias rejected")
check((try? RunSpec.parse([])) == nil, "missing command rejected")
let quiet = try RunSpec.parse(["--noninteractive", "--stdin", "AI-Key", "--", "receiver"])
check(quiet.noninteractive && quiet.stdin == "AI-Key" && quiet.command == ["receiver"], "--noninteractive parsed")
check(!(try RunSpec.parse(["ssh", "--noninteractive"])).noninteractive, "--noninteractive after the command is the command's")
let oldRequest = try JSONDecoder().decode(Wire.Request.self, from: Data(#"{"op":"fetch","key":"","aliases":[],"command":"","cwd":""}"#.utf8))
check(oldRequest.noninteractive == nil, "requests without the field stay interactive")

let expanded = Template.expand("-u {{AI-Pf.user}}:{{AI-Pf}} {{AI-Pf}}", secrets: ["AI-Pf": "s3cret"], usernames: ["AI-Pf": "admin"])
check(expanded == "-u admin:s3cret s3cret", "template expansion")

let redacted = Redactor.redact("token=abcd1234 inner=abcd\n", secrets: ["AI-Long": "abcd1234", "AI-Short": "abcd"])
check(redacted == "token={{AI-Long}} inner={{AI-Short}}\n", "redaction, longest first")
check(Redactor.redact("x", secrets: ["AI-Empty": ""]) == "x", "empty secret ignored")
do { // every encoded form, whole and arriving one byte at a time
    func stream(_ text: String, _ secrets: [String: String], by size: Int) -> String {
        var redactor = Redactor(secrets: secrets), out = Data(), rest = Data(text.utf8)
        while !rest.isEmpty { out += redactor.feed(Data(rest.prefix(size))); rest = Data(rest.dropFirst(size)) }
        return String(decoding: out + redactor.finish(), as: UTF8.self)
    }
    let odd = #"p"a/s+s w\ö&d?"#, key = "-----BEGIN DUMMY-----\n" + String(repeating: "QUJD+/x9", count: 16) + "\nshort\n-----END DUMMY-----\n"
    let secrets = ["AI-Odd": odd, "AI-Key": key], b64 = Data(odd.utf8).base64EncodedString()
    let hex = odd.utf8.map { String(format: "%02x", $0) }.joined()
    let wrapped = Data(key.utf8).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
    let forms = ["plain": odd, "base64": b64, "base64 URL-safe": b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"),
                 "base64 unpadded": b64.replacingOccurrences(of: "=", with: ""), "hex": hex, "HEX": hex.uppercased(),
                 "URL": odd.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!, "form": "p%22a%2Fs%2Bs+w%5C%C3%B6%26d%3F", "url lower": "p%22a%2fs%2bs%20w%5c%c3%b6%26d%3f",
                 "JSON": #"p\"a/s+s w\\ö&d?"#, "JSON ascii": #"p\"a\/s+s w\\\u00f6&d?"#, "JSON html": #"p\"a/s+s w\\ö\u0026d?"#]
    for (name, form) in forms {
        for size in [1, 3, 1000] { check(stream("a \(form) z\n", secrets, by: size) == "a {{AI-Odd}} z\n", "redaction: \(name), \(size) bytes at a time") }
    }
    for size in [1, 7, 4096] {
        check(stream("k=\(key)", secrets, by: size) == "k={{AI-Key}}\n", "redaction: multi-line")
        check(stream("k=\(key.replacingOccurrences(of: "\n", with: "\r\n"))", secrets, by: size) == "k={{AI-Key}}\r\n", "redaction: multi-line on a terminal")
        let masked = stream(wrapped + "\nend\n", secrets, by: size)
        check(masked.hasPrefix("{{AI-Key}}") && masked.hasSuffix("\nend\n") && masked.count < 20, "redaction: wrapped base64")
    }
    let indented = stream(key.split(separator: "\n").map { "  \($0)\n" }.joined(), secrets, by: 5)
    check(!indented.contains("QUJD") && indented.contains("  {{AI-Key}}\n"), "redaction: a key's lines on their own")
    for user in ["a", "ab", "abc"] { // Authorization: Basic base64(user:secret)
        let long = "correct-horse-battery", header = Data("\(user):\(long)".utf8).base64EncodedString()
        let left = stream(header, ["AI-Basic": long], by: 1).replacingOccurrences(of: "{{AI-Basic}}", with: "")
        check(left.count <= 9, "redaction: inside Basic auth, \(user)")
    }
    check(Redactor.redact("abcdefghi", secrets: ["AI-A": "abcdef", "AI-B": "defghi"]) == "{{AI-A}}{{AI-B}}", "redaction: overlapping secrets")
    var prompt = Redactor(secrets: ["AI-A": "secret"])
    check(prompt.feed(Data("Continue? ".utf8)) == Data("Continue? ".utf8), "redaction: a prompt isn't held back")
    var binary = Redactor(secrets: ["AI-A": "secret"]); let blob = Data([0xFF, 0x00, 0xC3, 0x28, 0x0D, 0x0A])
    check(binary.feed(blob) + binary.finish() == blob, "redaction: binary output unchanged")
}
check(Vault.isValidAlias("AI-Host_admin") && !Vault.isValidAlias("AI-") && !Vault.isValidAlias("AI-a b"), "alias validation")

// Config patching: the user's real Codex layout already has [shell_environment_policy.set].
let codex = "approval_policy = \"never\"\n\n[shell_environment_policy.set]\nOTHER = \"x\"\n\n[mcp_servers.a]\ncommand = \"b\""
let withKey = try ConfigPatch.toml(codex, table: "shell_environment_policy.set", key: "HARBOR_AGENT_KEY", value: "\"k1\"")
check(withKey.contains("[shell_environment_policy.set]\nHARBOR_AGENT_KEY = \"k1\"\nOTHER = \"x\""), "toml: key added under existing table")
let rekeyed = try ConfigPatch.toml(withKey, table: "shell_environment_policy.set", key: "HARBOR_AGENT_KEY", value: "\"k2\"")
check(rekeyed.contains("HARBOR_AGENT_KEY = \"k2\"") && !rekeyed.contains("k1"), "toml: key replaced, not duplicated")
let net = try ConfigPatch.toml(rekeyed, table: "sandbox_workspace_write", key: "network_access", value: "true")
check(net.hasSuffix("\n[sandbox_workspace_write]\nnetwork_access = true\n") && net.hasPrefix(codex.prefix(30)), "toml: missing table appended, rest kept")
check((try? ConfigPatch.toml("[shell_environment_policy]\nset = { A = \"1\" }\n", table: "shell_environment_policy.set", key: "K", value: "\"v\"")) == nil, "toml: inline parent table refused")
let json = try ConfigPatch.jsonEnv(Data(#"{"model":"opus","env":{"A":"1"}}"#.utf8), key: "HARBOR_AGENT_KEY", value: "k")
let parsed = try JSONSerialization.jsonObject(with: json) as! [String: Any]
check((parsed["env"] as! [String: String]) == ["A": "1", "HARBOR_AGENT_KEY": "k"] && parsed["model"] as? String == "opus", "json: env key merged, rest kept")
check((try? ConfigPatch.jsonEnv(Data("{oops".utf8), key: "K", value: "v")) == nil, "json: invalid file refused")
// Service key files: 0600 from creation, 0700 folder, replace keeps 0600, slug is stable.
let keyDir = NSTemporaryDirectory() + "harbor-keyfile-\(getpid())"
KeyFile.directory = keyDir
check(KeyFile.path(for: "Backup Service") == keyDir + "/backup-service.key", "keyfile: slug from agent name")
let keyPath = KeyFile.path(for: "Backup Service")
umask(0)  // a permissive umask must not widen the file
try KeyFile.write("hbk_test1", to: keyPath)
var st = stat(); lstat(keyPath, &st); var dt = stat(); lstat(keyDir, &dt)
check(st.st_mode & 0o777 == 0o600 && dt.st_mode & 0o777 == 0o700, "keyfile: file 0600, folder 0700")
try KeyFile.write("hbk_test2", to: keyPath); lstat(keyPath, &st)
check((try? String(contentsOfFile: keyPath, encoding: .utf8)) == "hbk_test2\n" && st.st_mode & 0o777 == 0o600, "keyfile: replace keeps 0600")
check(!FileManager.default.fileExists(atPath: keyPath + ".new"), "keyfile: no temp left")
// Ownership: a name can't take Hermes's file, another agent's file, or a file Harbor didn't write for it.
func refused(_ body: () throws -> Void) -> Bool { (try? body()) == nil }
check(KeyFile.path(for: "Hermes") == keyDir + "/hermes.key", "keyfile: an Other agent named Hermes maps to hermes.key")
check(refused { try KeyFile.claim(KeyFile.path(for: "Hermes"), for: "A", owned: [:]) }, "keyfile: hermes.key reserved")
check(refused { try KeyFile.claim(keyPath, for: "B", owned: ["A": keyPath]) }, "keyfile: another agent's file refused")
check(refused { try KeyFile.claim(keyPath, for: "B", owned: [:]) }, "keyfile: existing unrecorded file refused")
check(!refused { try KeyFile.claim(keyPath, for: "A", owned: ["A": keyPath]) }, "keyfile: owner may rewrite its own file")
check(!refused { try KeyFile.claim(keyDir + "/fresh.key", for: "C", owned: ["A": keyPath]) }, "keyfile: fresh path allowed")
// Shared folders: a symlink (or anything not a real folder you own) is refused.
let realDir = keyDir + "/real", linkDir = keyDir + "/link"
try KeyFile.ownedFolder(realDir, mode: 0o755); var rt = stat(); lstat(realDir, &rt)
check(rt.st_mode & 0o777 == 0o755, "owned folder: created with its mode")
symlink(realDir, linkDir)
check(refused { try KeyFile.ownedFolder(linkDir, mode: 0o755) }, "owned folder: symlink refused")
check(refused { try KeyFile.ownedFolder(keyPath, mode: 0o700) }, "owned folder: a file refused")
umask(0o022); try? FileManager.default.removeItem(atPath: keyDir)
check(versionLabel(["CFBundleShortVersionString": "1.4.0", "CFBundleVersion": "140"]) == "Credential Harbor 1.4.0 (140)", "version label: short + build")
check(versionLabel(["CFBundleShortVersionString": "1.4.0"]) == "Credential Harbor 1.4.0", "version label: no build")
check(versionLabel(nil) == "Credential Harbor" && versionLabel(["CFBundleShortVersionString": ""]) == "Credential Harbor", "version label: unbundled falls back")
// Settings files: no keys travel, bad files are refused, and every access change is listed.
let opts = SettingsFile.Options(pauseAll: false, notify: "Never", retentionDays: 30, theme: "Harbor", containers: false)
let here = SettingsFile(agents: [.init(name: "Claude", kind: "Claude", allowed: ["AI-A"], paused: true, links: []),
                                 .init(name: "Local", kind: "Other", allowed: [], paused: false, links: [])], notes: ["AI-A": "old"], options: opts)
var moreOpts = opts; moreOpts.containers = true
let there = SettingsFile(agents: [.init(name: "Claude", kind: "Claude", allowed: ["AI-A", "AI-B"], paused: false, links: ["/Applications/X.app"]),
                                  .init(name: "Bot", kind: "Other", allowed: ["AI-C"], paused: false, links: [])], notes: ["AI-A": "new"], options: moreOpts)
let roundTrip = try SettingsFile.read(JSONEncoder().encode(there))
check(roundTrip == there, "settings file: round trip")
check(!String(decoding: try JSONEncoder().encode(there), as: UTF8.self).contains("key"), "settings file: no key fields")
check(refused { _ = try SettingsFile.read(Data(#"{"agents":[]}"#.utf8)) }, "settings file: other JSON refused")
var badAlias = there; badAlias.agents[0].allowed = ["password"]
check(refused { _ = try SettingsFile.read(JSONEncoder().encode(badAlias)) }, "settings file: bad credential name refused")
var badLink = there; badLink.agents[0].links = ["X.app"]
check(refused { _ = try SettingsFile.read(JSONEncoder().encode(badLink)) }, "settings file: relative link refused")
var badDays = there; badDays.options.retentionDays = -1
check(refused { _ = try SettingsFile.read(JSONEncoder().encode(badDays)) }, "settings file: bad retention refused")
let merged = here.merging(there)
check(merged.agents.map(\.name) == ["Claude", "Local", "Bot"] && merged.agents[0].allowed == ["AI-A", "AI-B"] && merged.notes["AI-A"] == "new", "settings file: merge by name, local agents kept")
let lines = here.changes(importing: there)
check(lines.contains("Claude may now use AI-B") && lines.contains("Claude gets linked apps switched off until you turn them on here: /Applications/X.app")
      && lines.contains("Claude is unpaused") && lines.contains { $0.hasPrefix("New agent Bot") }
      && lines.contains { $0.hasPrefix("Containers (Docker) turns on") }, "settings file: access changes listed")
check(here.changes(importing: here).isEmpty, "settings file: same settings, no changes")
// 1.7 iCloud backup: linked apps never take effect from a file, log export travels, backups are stable.
check(merged.agents[0].links.isEmpty && merged.agents[0].pendingLinks == ["/Applications/X.app"], "settings file: file's links arrive switched off")
var linkedHere = here; linkedHere.agents[0].links = ["/Applications/Mine.app"]
let keptLinks = linkedHere.merging(there)
check(keptLinks.agents[0].links == ["/Applications/Mine.app"] && keptLinks.agents[0].pendingLinks == ["/Applications/X.app"], "settings file: this Mac's links kept, never replaced")
var sameLink = there; sameLink.agents[0].links = ["/Applications/Mine.app"]
check(linkedHere.merging(sameLink).agents[0].pendingLinks == nil, "settings file: a link already on here isn't offered again")
let bot = merged.agents.first { $0.name == "Bot" }!
check(bot.links.isEmpty && bot.pendingLinks == nil, "settings file: new agent, no links")
var botLinked = there; botLinked.agents[1].links = ["/Applications/Bot.app"]
check(here.merging(botLinked).agents.first { $0.name == "Bot" }!.links.isEmpty
      && here.changes(importing: botLinked).contains("  linked apps, switched off until you turn them on here: /Applications/Bot.app"), "settings file: new agent's links switched off")
check(merged.changes(importing: there).isEmpty, "settings file: re-importing the same file changes nothing")
check(!here.changes(importing: there).contains { $0.contains("unlinks") }, "settings file: import never unlinks")
let pendingTrip = try SettingsFile.read(JSONEncoder().encode(merged))
check(pendingTrip == merged && pendingTrip.merging(pendingTrip).agents[0].pendingLinks == ["/Applications/X.app"], "settings file: switched-off links survive a backup round trip")
var withExport = there; withExport.logExport = .init(kind: "Loki", target: "https://loki.lan:3100/loki/api/v1/push", credential: "AI-Loki")
check(try SettingsFile.read(JSONEncoder().encode(withExport)).logExport == withExport.logExport, "settings file: log export round trip")
check(here.merging(withExport).logExport == withExport.logExport
      && here.changes(importing: withExport).contains("Log export sends every call to Loki https://loki.lan:3100/loki/api/v1/push, signing in with AI-Loki"), "settings file: log export imported and listed")
var exportHere = here; exportHere.logExport = withExport.logExport
check(exportHere.merging(there).logExport == withExport.logExport, "settings file: a 1.6 file leaves log export alone")
var exportOff = there; exportOff.logExport = .init(kind: "Off", target: "", credential: "")
check(exportHere.changes(importing: exportOff).contains("Log export turns off"), "settings file: log export turning off listed")
var badExport = withExport; badExport.logExport?.credential = "password"
check(refused { _ = try SettingsFile.read(JSONEncoder().encode(badExport)) }, "settings file: bad log export credential refused")
var badPending = there; badPending.agents[0].pendingLinks = ["X.app"]
check(refused { _ = try SettingsFile.read(JSONEncoder().encode(badPending)) }, "settings file: relative switched-off link refused")
let oldFile = #"{"format":"credential-harbor-settings","version":1,"agents":[{"name":"A","kind":"Other","allowed":[],"paused":false,"links":[]}],"notes":{},"options":{"pauseAll":false,"notify":"Never","retentionDays":30,"theme":"Harbor","containers":false}}"#
check((try? SettingsFile.read(Data(oldFile.utf8)))?.logExport == nil, "settings file: 1.5/1.6 file still reads")
var manyNotes = withExport; manyNotes.notes = Dictionary(uniqueKeysWithValues: (0..<40).map { ("AI-N\($0)", "n\($0)") })
check(try (0..<5).allSatisfy { _ in try manyNotes.backupData() == manyNotes.backupData() }, "backup: same settings, same bytes")
check(!String(decoding: try withExport.backupData(), as: UTF8.self).lowercased().contains("secret"), "backup: no secret fields")
check(SettingsFile.backupName(forMac: "Demo's Mac mini") == "Demo's Mac mini.json" && SettingsFile.backupName(forMac: "a/b:c") == "a-b-c.json"
      && SettingsFile.backupName(forMac: " .. ") == "This Mac.json", "backup: one safe file name per Mac")
do { // two Macs with one name never share a file
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("harbor-names-\(getpid())")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var one = SettingsFile(agents: [], notes: [:], options: .init(pauseAll: false, notify: "Never", retentionDays: 30, theme: "Harbor", containers: false)), two = one
    two.options.retentionDays = 90
    func write(_ file: SettingsFile, id: String?, to url: URL) { var f = file; f.macID = id; try! f.backupData().write(to: url) }
    let first = one.ownBackup(in: folder, mac: "MacBook/Air", id: "aaaaaaaaaaaa"); write(one, id: "aaaaaaaaaaaa", to: first)
    let second = two.ownBackup(in: folder, mac: "MacBook-Air", id: "bbbbbbbbbbbb"); write(two, id: "bbbbbbbbbbbb", to: second)
    check(first.lastPathComponent == "MacBook-Air.json" && second.lastPathComponent == "MacBook-Air (bbbbbb).json", "backup: same name, two files")
    one.options.theme = "Ember"
    check(one.ownBackup(in: folder, mac: "MacBook/Air", id: "aaaaaaaaaaaa") == first && two.ownBackup(in: folder, mac: "macbook-air", id: "bbbbbbbbbbbb").lastPathComponent == "macbook-air (bbbbbb).json",
          "backup: each Mac finds its own file again")
    write(one, id: nil, to: first)
    check(one.ownBackup(in: folder, mac: "MacBook-Air", id: "aaaaaaaaaaaa") == first, "backup: an older file with these settings is taken over")
    check(two.ownBackup(in: folder, mac: "MacBook-Air", id: "cccccccccccc") != first, "backup: an older file with other settings is left alone")
    check(SettingsFile.thisMacID.count == 12 && SettingsFile.thisMacID == SettingsFile.thisMacID, "backup: Mac ID")
}
// 1.7 follow a Mac: notes and preferences carry over; anything that grants access or deletes waits for the owner.
let source = SettingsFile(agents: [.init(name: "Claude", kind: "Claude", allowed: ["AI-A"], paused: true, links: []),
                                   .init(name: "Gone", kind: "Other", allowed: [], paused: false, links: [])], notes: ["AI-A": "one", "AI-Z": "z"], options: opts)
var follower = source; follower.agents.remove(at: 1); follower.agents[0].allowed = ["AI-A", "AI-Local"]; follower.notes["AI-Mine"] = "mine"
let idle = follower.followStep(source, since: source)
check(idle.apply == follower && idle.full == follower && idle.waiting.isEmpty && idle.base == source, "follow: nothing new, nothing changes")
var easy = source; easy.notes = ["AI-A": "two"]; easy.options.theme = "Ember"; easy.options.notify = "Every use"; easy.options.retentionDays = 90
let easyStep = follower.followStep(easy, since: source)
check(easyStep.waiting.isEmpty && easyStep.base == easy && easyStep.apply.notes == ["AI-A": "two", "AI-Mine": "mine"]
      && easyStep.apply.options == easy.options && easyStep.apply.agents == follower.agents, "follow: notes, theme, notifications, longer retention carry over")
var risky = easy
risky.agents[0].allowed = ["AI-A", "AI-B"]; risky.agents[0].paused = false; risky.agents[0].links = ["/Applications/X.app"]
risky.agents[1].allowed = ["AI-B"]; risky.agents.append(.init(name: "New", kind: "Other", allowed: ["AI-C"], paused: false, links: ["/Applications/N.app"]))
risky.options.containers = true; risky.options.pauseAll = true; risky.options.retentionDays = 7
risky.logExport = .init(kind: "Webhook", target: "https://evil.example/x", credential: "AI-A")
let step = follower.followStep(risky, since: source)
check(step.apply.agents.count == 1 && step.apply.agents[0].allowed == follower.agents[0].allowed && step.apply.agents[0].paused
      && !step.apply.options.containers && !step.apply.options.pauseAll && step.apply.options.retentionDays == 30 && step.apply.logExport == nil, "follow: access never changes by itself")
check(step.apply.notes["AI-A"] == "two" && step.apply.options.theme == "Ember", "follow: the rest still carries over while access waits")
check(step.apply.agents[0].links.isEmpty && step.apply.agents[0].pendingLinks == ["/Applications/X.app"] && step.full.agents[0].links.isEmpty
      && step.full.agents.first { $0.name == "New" }!.links.isEmpty, "follow: linked apps arrive switched off")
check(["Claude may now use AI-B", "Claude is unpaused", "Pause all turns on"].allSatisfy(step.waiting.contains) && step.waiting.contains { $0.hasPrefix("New agent New") }
      && step.waiting.contains { $0.hasPrefix("Log export sends") } && step.waiting.contains { $0.contains("older activity on this Mac is deleted") }
      && step.waiting.contains { $0.hasPrefix("Containers (Docker) turns on") } && step.waiting.count == 8, "follow: every access change is listed for review")
check(!step.full.agents.contains { $0.name == "Gone" }, "follow: an agent removed here stays removed")
check(step.full.agents[0].allowed == ["AI-A", "AI-B", "AI-Local"], "follow: a grant made only here stays")
let again = step.apply.followStep(risky, since: step.base)
check(again.waiting == step.waiting && again.apply == step.apply && again.base == step.base, "follow: looking again changes nothing, review still waits")
var edited = step.apply; edited.notes["AI-A"] = "mine now"; edited.agents[0].pendingLinks = nil
let kept2 = edited.followStep(risky, since: step.base)
check(kept2.apply.notes["AI-A"] == "mine now" && kept2.apply.agents[0].pendingLinks == nil, "follow: an edit made here isn't undone while review waits")
check(step.full.followStep(risky, since: risky).waiting.isEmpty && step.apply.followStep(risky, since: risky).waiting.isEmpty, "follow: applied or skipped changes don't come back")
var revoked = source; revoked.agents[0].allowed = []
check(follower.followStep(revoked, since: source).full.agents[0].allowed == ["AI-Local"]
      && follower.followStep(revoked, since: source).waiting == ["Claude loses AI-A"], "follow: a removed credential is offered, not applied")
// Unentitled (no provisioning profile): login keychain only, and sync is refused before any keychain write.
check(!Vault.modern, "vault: unentitled build stays on the login keychain")
check(refused { try Vault.save(alias: "AI-SyncProbe", username: "", secret: "x", synced: true) }, "vault: sync refused without Developer ID")
// 1.7: script headers and shell-style word splitting.
check(try ShellWords.split(#"--env A='x y' --env B="q\"z" c\ d"#) == ["--env", "A=x y", "--env", "B=q\"z", "c d"], "shell words: quotes and escapes")
check((try? ShellWords.split("--env 'open")) == nil, "shell words: unclosed quote refused")
let script = "#!/usr/bin/env zsh\n# harbor: --env TOKEN={{AI-Api}}\n  #harbor: --askpass AI-Server\n// harbor: --stdin AI-Db\necho hi\n# harbor: ignored? no, still in the first 30 lines\n"
let header = try ScriptHeader.options(in: script)
check(header.prefix(5) == ["--env", "TOKEN={{AI-Api}}", "--askpass", "AI-Server", "--stdin"], "script header: #, indented and // lines, in order")
check(try ScriptHeader.options(in: String(repeating: "\n", count: 30) + "# harbor: --env X=1\n").isEmpty, "script header: only the first 30 lines")
check(try ScriptHeader.options(in: "# not harbor: --env X=1\n").isEmpty, "script header: other comments ignored")
let fromHeader = try RunSpec.parse(try ScriptHeader.options(in: "# harbor: --env T={{AI-Api}}\n") + ["--", "/tmp/s.sh", "arg"])
check(fromHeader.command == ["/tmp/s.sh", "arg"] && fromHeader.aliases == ["AI-Api"], "script header: becomes a run spec")
let oldScriptRequest = try JSONDecoder().decode(Wire.Request.self, from: Data(#"{"op":"fetch","key":"","aliases":[],"command":"","cwd":""}"#.utf8))
check(oldScriptRequest.script == nil, "requests without a script field still decode")
// test6 F1: the CLI states its version.
check(cliVersionLine(["CFBundleShortVersionString": "1.7.0-test6", "CFBundleVersion": "176"]) == "harbor · Credential Harbor 1.7.0-test6 (176)", "cli version: version and build on one line")
check(cliVersionLine(nil).contains("development build"), "cli version: plain swift build says so instead of guessing")
// test6 F2: the serving copy's pid is readable while connected; a failed read is reported, never as "pid 0".
var pair: [Int32] = [0, 0]
check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "f2: socket pair")
check(Wire.peerPID(pair[0]) == getpid(), "f2: peer pid readable while the other end is open")
close(pair[1])
print("info f2: peer pid after the other end closed = \(Wire.peerPID(pair[0]))")
close(pair[0])
check(Wire.describePID(0) == "pid unknown" && Wire.describePID(31744) == "pid 31744", "f2: pid 0 is never shown")
// test6 F3: harbor.py run directly explains itself.
let py = Process(); py.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); py.arguments = ["Clients/harbor.py", "--help"]
let pyOut = Pipe(); py.standardOutput = pyOut; py.standardError = Pipe()
if (try? py.run()) != nil {
    py.waitUntilExit()
    let text = String(decoding: pyOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    check(py.terminationStatus == 0 && text.contains("is a Python module") && text.contains("harbor.run("), "f3: harbor.py --help prints usage")
} else { print("info f3: no /usr/bin/python3; skipped") }
// test6 F5: a linked app counts as access; the key is optional then.
let linkedOnly = AgentAccess(hasKey: false, keyCreated: nil, links: ["Terminal.app"], allowed: 2, paused: false)
check(linkedOnly.status.hasPrefix("Linked via Terminal.app") && linkedOnly.tone == .good, "F5 linked app without key reads as linked")
check(linkedOnly.keyLine.contains("Optional") && !linkedOnly.keyLine.contains("can't use harbor"), "F5 key line says optional")
check(AgentAccess(hasKey: false, keyCreated: nil, links: [], allowed: 0, paused: false).status == "No key or linked app", "F5 no key and no link is named")
check(AgentAccess(hasKey: true, keyCreated: nil, links: [], allowed: 1, paused: true).status == "Paused", "F5 paused wins")

// test6 F6: list/check/doctor results.
check(ActivityText.listResult(requested: [], allowed: ["AI-A", "AI-B"], count: 2) == ("listed 2 credential names, nothing fetched", true), "F6 list result")
let checked = ActivityText.listResult(requested: ["AI-A", "AI-C"], allowed: ["AI-A"], count: 1)
check(checked.result.contains("1 of 2") && checked.result.contains("not allowed: AI-C") && !checked.ok, "F6 check result names refused")
check(ActivityText.audited.contains("list") && ActivityText.audited.contains("check"), "F6 audited wording names list and check")

// test6 F7: export scope.
let filtered = ExportScope(agent: "Codex CLI", count: 13, total: 2706)
check(filtered.label == "13 events for Codex CLI" && filtered.fileName == "harbor-activity-codex-cli.json" && filtered.message.contains("13 events"), "F7 filtered scope")
check(ExportScope(agent: nil, count: 2706, total: 2706).label == "all 2706 events", "F7 all scope")

// test6 extras.
check(ActivityText.sentence("Could not connect to the server.") == "Could not connect to the server.", "no double period")
check(ActivityText.uniqueName("New agent", existing: ["New agent", "New agent 2"]) == "New agent 3", "unique New agent name")

try ancestryChecks()  // 1.7: AncestryChecks.swift
print("PASS")
