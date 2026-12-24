import Foundation
import HarborCore

/// 1.7 checks: caller process chain, caller matching, grants/script locks and preflight, all with synthetic
/// process tables and credentials; then the real lookups on this Mac (read-only: process IDs and paths only).
func ancestryChecks() throws {
    let rexPath = "/Applications/Rex.app/Contents/MacOS/Rex"
    let paths: [pid_t: String] = [500: "/Users/Shared/CredentialHarbor/bin/harbor", 400: "/bin/zsh", 300: "/usr/bin/login", 200: rexPath]
    func table(_ parents: [pid_t: Ancestry.Step]) -> (pid_t) -> Ancestry.Step { { parents[$0] ?? .exited } }
    let full = Ancestry.walk(from: 500, path: { paths[$0] }, parent: table([500: .parent(400), 400: .parent(300), 300: .parent(200), 200: .parent(1)]))
    check(full == Ancestry.Result(paths: [paths[500]!, "/bin/zsh", "/usr/bin/login", rexPath], failure: nil), "ancestry: walks harbor → shell → login → Rex to launchd")
    let refused = Ancestry.walk(from: 500, path: { paths[$0] }, parent: table([500: .parent(400), 400: .parent(300), 300: .failed(errno: EPERM, bytes: 0)]))
    check(refused == Ancestry.Result(paths: [paths[500]!, "/bin/zsh", "/usr/bin/login"], failure: .lookup(pid: 300, errno: EPERM, bytes: 0)), "ancestry: a refused lookup stops and says where")
    check(refused.failure?.reason == "the parent lookup for process 300 failed (Operation not permitted, errno 1)", "ancestry: reason names pid and errno only")
    let short = Ancestry.walk(from: 500, path: { paths[$0] }, parent: table([500: .failed(errno: 0, bytes: 32)]))
    check(short.failure == .lookup(pid: 500, errno: 0, bytes: 32) && short.failure!.reason.contains("returned 32 of \(Ancestry.shortInfoSize) bytes"), "ancestry: a short record is a failure, not a parent")
    check(Ancestry.walk(from: 500, path: { paths[$0] }, parent: table([500: .parent(400)])).failure == .exited(pid: 400), "ancestry: a process that exited mid-walk stops it")
    check(Ancestry.walk(from: 500, path: { paths[$0] }, parent: table([500: .parent(400), 400: .parent(500)])).failure == .cycle(pid: 500), "ancestry: a loop is detected")
    check(Ancestry.walk(from: 500, path: { paths[$0] }, parent: table([500: .parent(500)])).failure == .cycle(pid: 500), "ancestry: a process that is its own parent is a loop")
    let deep = Ancestry.walk(from: 10_000, path: { "/p/\($0)" }, parent: { .parent($0 - 1) })
    check(deep.failure == .limit(Ancestry.limit) && deep.paths.count == Ancestry.limit, "ancestry: stops at the traversal limit (32)")
    check(Ancestry.walk(from: 33, path: { "/p/\($0)" }, parent: { .parent($0 - 1) }).failure == nil, "ancestry: 32 levels below launchd fits")
    check(Ancestry.walk(from: 0, path: { _ in "x" }, parent: { _ in .parent(1) }) == Ancestry.Result(paths: [], failure: .noPeer), "ancestry: no peer (TCP) is its own case")
    check(Ancestry.walk(from: 1, path: { _ in "x" }, parent: { _ in .parent(0) }) == Ancestry.Result(paths: [], failure: nil), "ancestry: launchd itself is complete")

    // Which agent a request belongs to (synthetic agents and keys).
    let fakeHash: (String) -> String = { "h(" + $0 + ")" }
    let keyHashes: [String?] = ["h(key-rex)", nil, "h(key-other)"]
    let links = [["/Applications/Rex.app"], ["/System/Applications/Utilities/Terminal.app"], []]
    let rexChain = Ancestry.Result(paths: [paths[500]!, "/bin/zsh", "/usr/bin/login", rexPath], failure: nil)
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: links, lineage: rexChain, hash: fakeHash) == .linked(0), "caller: ordinary Rex login shell matches the Rex link")
    let terminal = Ancestry.Result(paths: ["/bin/zsh", "/usr/bin/login", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"], failure: nil)
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: links, lineage: terminal, hash: fakeHash) == .linked(1), "caller: ordinary Terminal shell matches an explicitly linked Terminal")
    check(CallerMatch.resolve(key: "key-other", keyHashes: keyHashes, links: links, lineage: rexChain, hash: fakeHash) == .keyed(2), "caller: an explicit key wins over a linked app")
    check(CallerMatch.resolve(key: "wrong", keyHashes: keyHashes, links: links, lineage: rexChain, hash: fakeHash) == .unknownKey, "caller: an invalid explicit key stays denied, even from a linked app")
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: [["/Applications/Rex.app"]], lineage: terminal, hash: fakeHash) == .unlinked(app: "/System/Applications/Utilities/Terminal.app"), "caller: an unlinked app is reported as unlinked")
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: [["/Applications/Rex.app"]], lineage: Ancestry.Result(paths: ["/Applications/Rex.apps/Contents/MacOS/x"], failure: nil), hash: fakeHash) == .unlinked(app: nil), "caller: a look-alike path is not the link")
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: links, lineage: refused, hash: fakeHash) == .lookupFailed(.lookup(pid: 300, errno: EPERM, bytes: 0), checked: 3, app: nil), "caller: a failed lookup is not reported as unlinked")
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: [["/usr/bin"]], lineage: refused, hash: fakeHash) == .linked(0), "caller: a link below the failure point still counts")
    check(CallerMatch.resolve(key: "", keyHashes: keyHashes, links: links, lineage: Ancestry.Result(paths: [], failure: .noPeer), hash: fakeHash) == .lookupFailed(.noPeer, checked: 0, app: nil), "caller: TCP without a key needs a key")

    // Grants and script locks, shared by fetch and preflight (synthetic credentials; no secret involved).
    var hashCalls = 0
    let approvedHashes = ["/Users/u/backup.harbor.sh": "aaa"]
    func hasher(_ current: [String: String]) -> (String) -> String? { { hashCalls += 1; return current[$0] } }
    let allowed: Set = ["AI-Api", "AI-Mdm"], vault: Set = ["AI-Api", "AI-Mdm"]
    check(Permission.check(aliases: ["AI-Api"], allowed: allowed, inVault: vault, pins: ["AI-Mdm": approvedHashes], script: nil, fileHash: hasher([:])) == .allowed && hashCalls == 0, "permission: unlocked credential, no script read")
    check(Permission.check(aliases: ["AI-Other"], allowed: allowed, inVault: vault, pins: [:], script: nil, fileHash: hasher([:])) == .notAllowed(alias: "AI-Other"), "permission: credential not granted")
    check(Permission.check(aliases: ["AI-Api"], allowed: allowed, inVault: ["AI-Mdm"], pins: [:], script: nil, fileHash: hasher([:])) == .notAllowed(alias: "AI-Api"), "permission: revoked (no longer in the vault)")
    check(Permission.check(aliases: ["AI-Mdm"], allowed: allowed, inVault: vault, pins: ["AI-Mdm": approvedHashes], script: nil, fileHash: hasher([:])) == .lockedToScripts(alias: "AI-Mdm", approved: ["/Users/u/backup.harbor.sh"]), "permission: locked credential outside a script")
    check(Permission.check(aliases: ["AI-Mdm"], allowed: allowed, inVault: vault, pins: ["AI-Mdm": approvedHashes], script: "/tmp/other.sh", fileHash: hasher(["/tmp/other.sh": "aaa"])) == .lockedToScripts(alias: "AI-Mdm", approved: ["/Users/u/backup.harbor.sh"]), "permission: unapproved script")
    check(Permission.check(aliases: ["AI-Mdm"], allowed: allowed, inVault: vault, pins: ["AI-Mdm": approvedHashes], script: "/Users/u/backup.harbor.sh", fileHash: hasher(["/Users/u/backup.harbor.sh": "bbb"])) == .scriptChanged(alias: "AI-Mdm", script: "/Users/u/backup.harbor.sh"), "permission: modified script")
    check(Permission.check(aliases: ["AI-Mdm"], allowed: allowed, inVault: vault, pins: ["AI-Mdm": approvedHashes], script: "/Users/u/backup.harbor.sh", fileHash: hasher([:])) == .scriptChanged(alias: "AI-Mdm", script: "/Users/u/backup.harbor.sh"), "permission: unreadable script")
    check(Permission.check(aliases: ["AI-Api", "AI-Mdm"], allowed: allowed, inVault: vault, pins: ["AI-Mdm": approvedHashes], script: "/Users/u/backup.harbor.sh", fileHash: hasher(["/Users/u/backup.harbor.sh": "aaa"])) == .allowed, "permission: approved, unchanged script")
    check(Wire.features.contains("preflight") && Wire.features.contains("script"), "wire: preflight advertised next to script")
    let preflightRequest = try JSONDecoder().decode(Wire.Request.self, from: JSONEncoder().encode(Wire.Request(op: "preflight", aliases: ["AI-Mdm"], noninteractive: true, script: "/Users/u/backup.harbor.sh")))
    check(preflightRequest.op == "preflight" && preflightRequest.key.isEmpty && preflightRequest.noninteractive == true, "wire: preflight request round-trips")

    // The real lookups on this Mac.
    check(Ancestry.parent(getpid()) == .parent(getppid()), "live: short record gives this process's parent")
    let me = Ancestry.of(getpid())
    check(me.failure == nil && me.paths.first?.hasSuffix("/HarborChecks") == true, "live: this process's chain reaches launchd")
    let gone = Process(); gone.executableURL = URL(fileURLWithPath: "/usr/bin/true"); try gone.run(); gone.waitUntilExit()
    check(Ancestry.parent(gone.processIdentifier) == .exited, "live: an exited process reads as exited")
    guard getuid() != 0 else { print("info live: running as root, root-owned lookups skipped"); return }
    let ps = Process(), pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-axo", "pid=,uid=,comm="]; ps.standardOutput = pipe
    try ps.run(); let listing = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); ps.waitUntilExit()
    let rootProcs = listing.split(separator: "\n").compactMap { line -> (pid_t, String)? in
        let field = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard field.count == 3, let pid = pid_t(field[0]), pid > 1, field[1] == "0" else { return nil }
        return (pid, String(field[2]))
    }
    let isLogin = { (name: String) in name == "login" || name.hasSuffix("/login") }
    let logins = rootProcs.filter { isLogin($0.1) }
    let sample = logins.map(\.0) + rootProcs.filter { !isLogin($0.1) }.prefix(5).map(\.0)
    var shortOK = 0, legacyRefused = 0, legacyErrnos = Set<Int32>()
    for pid in sample {
        if case .parent = Ancestry.parent(pid) { shortOK += 1 }
        if case let .failed(code, _) = Ancestry.legacyParent(pid) { legacyRefused += 1; legacyErrnos.insert(code) }
    }
    print("info live: \(logins.count) root-owned login process(es); \(sample.count) root-owned processes sampled: short record ok \(shortOK), old full record refused \(legacyRefused) (errno \(legacyErrnos.sorted().map(String.init).joined(separator: ",")))")
    check(!sample.isEmpty && shortOK == sample.count, "live: short record readable for root-owned processes")
    for login in logins {
        let walked = Ancestry.of(login.0)
        print("info live: walk from login \(login.0): \(walked.paths.count) processes, ends \(walked.failure?.reason ?? "at launchd"), apps \(walked.paths.compactMap(CallerMatch.appBundle))")
        check(walked.failure == nil, "live: walk from root-owned login \(login.0) reaches launchd")
    }
}
