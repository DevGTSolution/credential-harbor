import AppKit
import HarborCore

/// One Credential Harbor per login. A second launch (a login item, Finder, `open`, an older CLI starting the app by
/// name) never takes the socket from a running broker: it brings the running copy forward and quits.
/// Older builds don't know this rule and still take the socket when they start, so the running app also watches
/// for other copies and offers to quit them.
enum SingleInstance {
    static let bundleIDs: Set<String> = ["com.devgtsolution.credentialharbor", "local.credentialharbor"]

    /// Other Credential Harbor processes in this session, any version or copy (rollback copies included).
    static func others() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            app.processIdentifier != getpid() && !app.isTerminated &&
                (bundleIDs.contains(app.bundleIdentifier ?? "") || app.executableURL?.lastPathComponent == "CredentialHarbor")
        }
    }

    /// The process answering on the socket right now, if any. 0 means "another copy answered, pid unknown".
    /// test6 F2: the pid is read right after connect. Read after the reply (as before), the broker may already
    /// have closed its end, LOCAL_PEERPID then fails, and a second launch saw "pid 0", found no such app and stayed.
    static func brokerPID() -> pid_t? {
        guard let fd = Wire.connect() else { return nil }
        defer { close(fd) }
        let pid = Wire.peerPID(fd)
        let channel = LineChannel(fd)
        guard (try? channel.send(Wire.Request(op: "hello"))) != nil, let answer = try? channel.receive(Wire.Response.self), answer.ok else { return nil }
        return pid
    }

    /// The copy to hand over to: the one with the socket's pid, else (pid unknown) the earliest-started other copy.
    static func servingApp(_ pid: pid_t) -> NSRunningApplication? {
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid) { return app }
        return others().min { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
    }

    /// First thing at launch. Exits this process if another copy is the broker, or becomes it within a few seconds.
    static func enforce() {
        var serving = brokerPID()
        let me = (NSRunningApplication.current.launchDate ?? Date(), getpid())
        let earlier = others().contains { (($0.launchDate ?? .distantPast), $0.processIdentifier) < me }
        if serving == nil, earlier {
            // An older copy is starting (e.g. both launched at login): give it a moment to open the socket.
            // Only the later copy waits, so two copies starting together never both wait and then both serve.
            for _ in 0..<10 where serving == nil { usleep(500_000); serving = brokerPID() }
        }
        guard let serving, serving != getpid() else { return }
        yield(to: serving)
    }

    /// Another copy serves agents: bring its window forward and quit this one, before any window of ours opens.
    /// Never stays running beside it, even when its pid is unknown (test6 F2).
    static func yield(to serving: pid_t) -> Never {
        // ponytail: "just started" stands in for "launched as a login item" (not knowable this early); a copy
        // that has run for over a minute means someone opened Harbor again, so show its window.
        if let running = servingApp(serving), let url = running.bundleURL,
           Date().timeIntervalSince(running.launchDate ?? Date()) > 60 {
            let done = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in done.signal() }
            _ = done.wait(timeout: .now() + 3)
        }
        exit(0)
    }

    static func describe(_ pid: pid_t) -> String { Wire.describePID(pid) }

    /// Asks every other copy to quit, then force-quits any still running after 3 seconds.
    static func quitOthers() async {
        let copies = others()
        copies.forEach { $0.terminate() }
        try? await Task.sleep(for: .seconds(3))
        copies.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }
}
