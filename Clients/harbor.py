"""Credential Harbor for Python scripts.

    import sys; sys.path.insert(0, "/Users/Shared/CredentialHarbor/bin")
    import harbor
    harbor.run(["curl", "-fsS", "-H", "Authorization: Bearer {{AI-Api}}", "https://api.example.com/me"])
    harbor.run(["./sync.py"], env={"TOKEN": "{{AI-Api}}"}, capture_output=True, text=True)

The secret goes only to the command harbor starts, never into this Python process. Output is
redacted by harbor. Like the harbor CLI, it needs HARBOR_AGENT_KEY in the environment unless the owner
linked the app it runs in (e.g. Terminal.app) to the agent.
"""
import subprocess

HARBOR = "/Users/Shared/CredentialHarbor/bin/harbor"


def run(command, env=None, askpass=None, stdin=None, noninteractive=False, **kwargs):
    """harbor run: returns subprocess.CompletedProcess. Extra kwargs go to subprocess.run."""
    args = [HARBOR, "run"]
    for name, value in (env or {}).items():
        args += ["--env", f"{name}={value}"]
    if askpass:
        args += ["--askpass", askpass]
    if stdin:
        args += ["--stdin", stdin]
    if noninteractive:
        args.append("--noninteractive")
    return subprocess.run(args + ["--", *command], **kwargs)


def check(*aliases):
    """True if this agent may use every alias."""
    return subprocess.run([HARBOR, "check", *aliases], capture_output=True).returncode == 0


def credentials():
    """harbor list as dicts: alias, username, note. No secrets."""
    out = subprocess.run([HARBOR, "list"], capture_output=True, text=True, check=True).stdout
    found = []
    for line in out.splitlines():
        if not line.startswith("AI-"):
            continue
        alias, *rest = line.split("\t")
        user = rest[0][5:] if rest and rest[0].startswith("user=") else ""
        note = rest[-1] if rest and not rest[-1].startswith("user=") else ""
        found.append({"alias": alias, "username": user, "note": note})
    return found


def _main(argv):
    """Run directly (python3 harbor.py ...): it is a module to import, so explain that; --version asks the CLI."""
    import sys
    if argv[:1] in (["--version"], ["-V"]):
        return subprocess.run([HARBOR, "--version"]).returncode
    sys.stdout.write("harbor.py is a Python module, not a command. Import it:\n\n" + __doc__.split("\n", 1)[1].lstrip("\n")
                     + "\nFunctions: run(command, env=, askpass=, stdin=, noninteractive=), check(*aliases), credentials().\n"
                     + "For the command line, use " + HARBOR + " (harbor --help).\n")
    return 0 if argv[:1] in ([], ["-h"], ["--help"], ["help"]) else 64


if __name__ == "__main__":
    import sys
    sys.exit(_main(sys.argv[1:]))
