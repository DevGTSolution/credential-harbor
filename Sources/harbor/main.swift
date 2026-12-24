import CryptoKit
import Foundation
import HarborCore

// The `harbor` CLI. Lives at /Users/Shared/CredentialHarbor/bin/harbor so every local user
// (the owner, service accounts) can run it. It asks Credential Harbor.app for secrets over a socket and runs
// the command as the caller. It never reads the Keychain itself.

let args = CommandLine.arguments
signal(SIGPIPE, SIG_IGN)

let versionLine = cliVersionLine(Bundle.main.infoDictionary)
let help = """
\(versionLine)
Credential Harbor: use approved credentials without seeing them.

  harbor list                         credentials this agent may use (no secrets)
  harbor doctor                       why harbor can't reach the app or your key fails
  harbor run [options] [--] cmd ...   run cmd with credentials injected; output is redacted
  harbor script FILE [args ...]       run a script with the options on its `# harbor:` lines
  harbor script --check FILE          permission check for that script only: agent, grants and script
                                      approval; reads no secret and runs nothing (doctor checks the
                                      connection and key instead)
  harbor ssh AI-X [ssh args ...]      ssh with AI-X answering the password and `sudo -S`
  harbor check AI-X ...               exit 0 if this agent may use them all, 77 if not
  harbor completion zsh               zsh completion: eval "$(harbor completion zsh)"
  harbor --version                    print the version and build

Options (repeatable --env):
  --env NAME=VALUE    set env var; {{AI-X}} = password, {{AI-X.user}} = username
  --askpass AI-X      answer ssh password prompts and `sudo -A` with AI-X
  --stdin AI-X        write AI-X's password to the command's stdin (`sudo -S`)
  --noninteractive    for background jobs: never start the app or show a dialog;
                      exit 64 if the app lacks this mode, 77 if denied or the
                      keychain is locked or would prompt, 69 if the app isn't running
  {{AI-X}} / {{AI-X.user}} may also appear directly in cmd arguments.

Scripts (zsh, bash, Python, …) declare what they need near the top:
  # harbor: --env TOKEN={{AI-Api}} --askpass AI-Server
and run with `harbor script ./file`. A credential the owner locked to scripts
works only this way, and only for approved, unchanged scripts.

Examples:
  harbor run --stdin AI-Server -- ssh server.local 'sudo -S -p "" launchctl list'
  harbor run --askpass AI-Server -- ssh admin@server.local uptime
  harbor run -- curl -sk -u '{{AI-Router.user}}:{{AI-Router}}' https://router.lan/api/status
  harbor run --env TF_VAR_client_secret='{{AI-CloudAPI}}' -- terraform plan
  harbor ssh AI-Server admin@server.local 'sudo -S -p "" launchctl list'

Identifies the agent by HARBOR_AGENT_KEY in the environment, or, with no key, by the app it runs in
(when the owner linked that app, e.g. Terminal.app, to the agent). `harbor doctor` shows which.
Exit 77 = not allowed (tell the owner which AI- name you need), 69 = Harbor app not running.
Do not try to print or decode secrets.
"""

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data("harbor: \(message)\n".utf8))
    exit(code)
}

// ssh/sudo call us back as their askpass helper with a prompt argument.
if let secret = ProcessInfo.processInfo.environment[Runner.askpassVariable], !["list", "run", "script", "ssh", "check", "completion", "help", "doctor", "version", "--version", "-V"].contains(args.dropFirst().first ?? "") {
    print(secret)
    exit(0)
}

func session() -> LineChannel {
    if let fd = Wire.connect() { return LineChannel(fd) }
    if getuid() == directoryOwner() {
        // The owner's own call can start the app; other users must wait for the owner's session.
        // Start the exact copy that installed this CLI. By name, macOS may pick any registered copy (a rollback
        // copy or a build folder), which then runs next to the real one.
        let recorded = (try? String(contentsOfFile: Wire.appPathFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = recorded.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: app.map { ["-gj", $0] } ?? ["-gj", "-a", "Credential Harbor"])
        for _ in 0..<20 { usleep(500_000); if let fd = Wire.connect() { return LineChannel(fd) } }
    }
    fail(Wire.explain(errno) + " Run `harbor doctor` for details.", 69)
}

/// Background mode: doesn't start the app, and asks the broker whether it supports the mode
/// before sending any fetch, so an older app never gets a request it would answer with a dialog.
func quietSession() -> LineChannel {
    func open() -> LineChannel {
        guard let fd = Wire.connect() else { fail(Wire.explain(errno), 69) }
        return LineChannel(fd)
    }
    let probe = open()
    let features: [String]
    do {
        try probe.send(Wire.Request(op: "hello"))
        features = try probe.receive(Wire.Response.self)?.features ?? []
    } catch { fail("\(error)", 69) }
    guard features.contains("noninteractive") else { fail("This Credential Harbor app doesn't support --noninteractive. Update and relaunch it.", 64) }
    return open()
}

/// Prints what this process can see, so an agent can tell its owner why harbor fails. No secrets.
func doctor() -> Never {
    let user = getpwuid(getuid()).map { String(cString: $0.pointee.pw_name) } ?? "?"
    print("user        \(user) (uid \(getuid()))")
    print("cwd         \(FileManager.default.currentDirectoryPath)")
    print("agent key   \(key.isEmpty ? "not set (fine if the owner linked this agent's app)" : "set (\(key.count) chars)")")
    print("socket      \(FileManager.default.fileExists(atPath: Wire.socketPath) ? "present" : "not visible") at \(Wire.socketPath)")
    guard let fd = Wire.connect() else { print("connect     FAILED: \(Wire.explain(errno))"); exit(69) }
    print("connect     ok")
    let channel = LineChannel(fd)
    do {
        try channel.send(Wire.Request(op: "list", key: key, command: "harbor doctor", cwd: FileManager.default.currentDirectoryPath))
        guard let response = try channel.receive(Wire.Response.self) else { print("broker      closed the connection"); exit(69) }
        if response.ok {
            print("agent       \(response.agent ?? "?")")
            print("may use     \(response.credentials.map(\.alias).joined(separator: ", ").nilIfEmpty ?? "nothing yet")")
            exit(0)
        }
        print("broker      DENIED: \(response.error ?? "?")"); exit(77)
    } catch { print("broker      error: \(error)"); exit(69) }
}

extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

func directoryOwner() -> uid_t? {
    var info = stat()
    return lstat(Wire.directory, &info) == 0 ? info.st_uid : nil
}

let key = ProcessInfo.processInfo.environment[Wire.keyVariable] ?? ""

/// Fetches the spec's credentials, runs the command with them and exits with its status.
func run(_ spec: RunSpec, script: String? = nil) -> Never {
    let channel = spec.noninteractive ? quietSession() : session()
    var status: Int32 = 1
    do {
        try channel.send(Wire.Request(op: "fetch", key: key, aliases: spec.aliases.sorted(),
                                      command: spec.command.joined(separator: " "), cwd: FileManager.default.currentDirectoryPath,
                                      noninteractive: spec.noninteractive ? true : nil, script: script))
        guard let response = try channel.receive(Wire.Response.self) else { fail("Credential Harbor closed the connection.", 69) }
        guard response.ok else { fail(response.error ?? "denied", 77) }
        var secrets: [String: String] = [:], usernames: [String: String] = [:]
        for credential in response.credentials { secrets[credential.alias] = credential.secret; usernames[credential.alias] = credential.username }
        let askpass = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().path
        do {
            status = try Runner.execute(spec, secrets: secrets, usernames: usernames, askpassExecutable: askpass) { data, isError in
                (isError ? FileHandle.standardError : FileHandle.standardOutput).write(data)
            }
        } catch { FileHandle.standardError.write(Data("harbor: could not start \(spec.command[0]): \(error.localizedDescription)\n".utf8)); status = 127 }
        try? channel.send(Wire.Request(op: "done", exit: status))
    } catch { fail("\(error)", 69) }
    exit(status)
}

/// `harbor script --check FILE` (1.7): asks Harbor whether this exact script, as it is now, may use the credentials
/// its `# harbor:` lines name. Harbor runs every check a fetch would, then answers without reading a secret.
/// The script is never run. Exit 0 if allowed, 77 if not, 64 if the app predates the check.
func preflight(_ spec: RunSpec, script path: String) -> Never {
    guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)", 64) }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    print("script      \(path)")
    print("sha256      \(digest)")
    print("executable  \(FileManager.default.isExecutableFile(atPath: path) ? "yes" : "NO (harbor script would refuse it: chmod +x)")")
    print("needs       \(spec.aliases.sorted().joined(separator: ", ").nilIfEmpty ?? "no credentials")")
    let channel = session()
    do {
        try channel.send(Wire.Request(op: "hello"))
        let features = try channel.receive(Wire.Response.self)?.features ?? []
        guard features.contains("preflight") else { fail("This Credential Harbor app predates `harbor script --check` (1.7). Nothing was checked or run.", 64) }
        let ask = session()
        try ask.send(Wire.Request(op: "preflight", key: key, aliases: spec.aliases.sorted(), command: "preflight \(path)",
                                  cwd: FileManager.default.currentDirectoryPath, noninteractive: true, script: path))
        guard let response = try ask.receive(Wire.Response.self) else { fail("Credential Harbor closed the connection.", 69) }
        guard response.ok else { print("result      DENIED: \(response.error ?? "denied")"); exit(77) }
        print("agent       \(response.agent ?? "?")")
        for credential in response.credentials { print("  \(credential.alias)\tallowed, \(credential.note)") }
        print("result      allowed. No secret was read and the script was not run.")
        exit(0)
    } catch { fail("\(error)", 69) }
}

let zshCompletion = #"""
#compdef harbor
# Credential Harbor. In ~/.zshrc, after compinit:  eval "$(harbor completion zsh)"
_harbor_aliases() { local -a names; names=(${(f)"$(harbor list 2>/dev/null | cut -f1 | grep '^AI-')"}); _describe 'credential' names }
_harbor() {
  local -a commands
  commands=('list:credentials this agent may use' 'doctor:why harbor fails' 'run:run a command with credentials'
            'script:run a script with # harbor: options' 'ssh:ssh with a credential' 'check:check access to credentials'
            'completion:shell completion')
  if (( CURRENT == 2 )); then _describe 'command' commands; return; fi
  case $words[2] in
    check) _harbor_aliases ;;
    ssh) if (( CURRENT == 3 )); then _harbor_aliases; else _hosts; fi ;;
    script) if (( CURRENT == 3 )); then _files; else _files; fi ;;
    run) case $words[CURRENT-1] in --askpass|--stdin) _harbor_aliases ;; *) _files ;; esac ;;
    completion) compadd zsh ;;
  esac
}
compdef _harbor harbor
"""#

switch args.dropFirst().first {
case "list":
    let channel = session()
    do {
        try channel.send(Wire.Request(op: "list", key: key, command: "harbor list", cwd: FileManager.default.currentDirectoryPath))
        guard let response = try channel.receive(Wire.Response.self) else { fail("Credential Harbor closed the connection.", 69) }
        guard response.ok else { fail(response.error ?? "denied", 77) }
        if response.credentials.isEmpty { print("\(response.agent ?? "This agent") has no credentials yet. Ask the owner to tick some in Credential Harbor → Agents.") }
        for credential in response.credentials {
            var line = credential.alias
            if !credential.username.isEmpty { line += "\tuser=\(credential.username)" }
            // One line per credential, so a multi-line note is joined with " / ".
            if !credential.note.isEmpty { line += "\t" + credential.note.split(whereSeparator: \.isNewline).joined(separator: " / ") }
            print(line)
        }
    } catch { fail("\(error)", 69) }
case "run":
    let spec: RunSpec
    do { spec = try RunSpec.parse(Array(args.dropFirst(2))) } catch { fail("\(error)\n\n\(help)", 64) }
    run(spec)
case "script":
    let checkOnly = args.count >= 3 && args[2] == "--check"
    let file = checkOnly ? 3 : 2
    guard args.count > file else { fail("usage: harbor script FILE [args ...]  or  harbor script --check FILE", 64) }
    let path = URL(fileURLWithPath: args[file]).standardizedFileURL.resolvingSymlinksInPath().path
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("can't read \(path)", 64) }
    if checkOnly {
        let checked: RunSpec
        do { checked = try RunSpec.parse(try ScriptHeader.options(in: text) + ["--", path]) } catch { fail("\(error) (in the `# harbor:` lines of \(path))", 64) }
        preflight(checked, script: path)
    }
    guard FileManager.default.isExecutableFile(atPath: path) else { fail("\(path) isn't executable: chmod +x it and give it a #! line", 64) }
    let spec: RunSpec
    do { spec = try RunSpec.parse(try ScriptHeader.options(in: text) + ["--", path] + args.dropFirst(3)) } catch { fail("\(error) (in the `# harbor:` lines of \(path))", 64) }
    guard spec.command.first == path else { fail("`# harbor:` lines in \(path) may only hold options (--env, --askpass, --stdin, --noninteractive), not a command", 64) }
    run(spec, script: path)
case "ssh":
    guard args.count >= 4, Vault.isValidAlias(args[2]) else { fail("usage: harbor ssh AI-X [--noninteractive] [ssh args ...] host [command]", 64) }
    var rest = Array(args.dropFirst(3))
    var spec = RunSpec(askpass: args[2], stdin: args[2])
    if rest.first == "--noninteractive" { spec.noninteractive = true; rest.removeFirst() }
    spec.command = ["ssh"] + rest
    run(spec)
case "check":
    let wanted = Array(args.dropFirst(2))
    guard !wanted.isEmpty else { fail("usage: harbor check AI-X ...", 64) }
    for alias in wanted where !Vault.isValidAlias(alias) { fail("\(alias) isn't an AI- name", 64) }
    let channel = session()
    do {
        try channel.send(Wire.Request(op: "list", key: key, aliases: wanted, command: (["harbor", "check"] + wanted).joined(separator: " "), cwd: FileManager.default.currentDirectoryPath))
        guard let response = try channel.receive(Wire.Response.self) else { fail("Credential Harbor closed the connection.", 69) }
        guard response.ok else { fail(response.error ?? "denied", 77) }
        let mine = Set(response.credentials.map(\.alias))
        for alias in wanted { print("\(alias)\t\(mine.contains(alias) ? "allowed" : "not allowed")") }
        exit(wanted.allSatisfy(mine.contains) ? 0 : 77)
    } catch { fail("\(error)", 69) }
case "completion":
    guard args.dropFirst(2).first == "zsh" else { fail("usage: harbor completion zsh", 64) }
    print(zshCompletion)
case "doctor":
    doctor()
case "help", "-h", "--help", nil:
    print(help)
case "version", "--version", "-V":
    print(versionLine)
default:
    fail("unknown command \(args[1])\n\n\(help)", 64)
}
