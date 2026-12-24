# Credential Harbor how-to guide

Step-by-step recipes. The [README](../README.md) explains what Harbor is and its security model; read
that section before granting anything you care about.

* [1. Install](#1-install)
* [2. Add your first credential](#2-add-your-first-credential)
* [3. Connect an agent](#3-connect-an-agent)
* [4. Run commands with credentials](#4-run-commands-with-credentials)
* [5. Scheduled jobs and services](#5-scheduled-jobs-and-services)
* [6. Agents in Docker](#6-agents-in-docker)
* [7. Day-to-day: rotate, pause, revoke](#7-day-to-day-rotate-pause-revoke)
* [8. Move to another Mac](#8-move-to-another-mac)
* [9. Troubleshooting](#9-troubleshooting)
* [10. Developer ID setup (paid account)](#10-developer-id-setup-paid-account)

## 1. Install

You need macOS 15 or later and Xcode 16 or later.

```sh
git clone https://github.com/DevGTSolution/credential-harbor.git
cd credential-harbor
zsh build-app.sh --install
```

1. Open **~/Applications/Credential Harbor.app**. It starts in the menu bar (shield icon), not the Dock.
2. Click the icon → **Open Credential Harbor**.
3. **Settings → Launch at login**: turn on **Start Credential Harbor in the menu bar at login**.
   `harbor` only works while the app is running.
4. Check the CLI: `harbor help`. It lives at `/Users/Shared/CredentialHarbor/bin/harbor`, linked from
   `~/.local/bin/harbor`.

Sign with an Apple Development certificate if you can (see the README's **Signing matters**).
Otherwise macOS asks for Keychain access again after every rebuild.

## 2. Add your first credential

Credential names start with `AI-`, for example `AI-Server` or `AI-CloudAPI`.

**Either** add it in the app: **Credentials → Add**, then enter the name, username (optional),
secret and a note for agents ("admin on server.local; sudo works").

**Or** keep it in your login keychain: create a password item named `AI-Server` in Keychain Access,
then click **Scan** (↻) in Harbor and approve it.

The note is what agents see in `harbor list`, so say what the credential is for. Never put a secret in it.

To tell an AI which credential to use, copy its name: the copy button next to the name on its page,
or right-click it in the list → **Copy Name**. This copies the name only, never the secret.

## 3. Connect an agent

1. **Agents → Add**, pick the type (Claude, Codex, Cursor, Hermes, Other), then **Generate Key**.
2. Give it the key:
   * **Claude Code / Codex:** **Add Key to … Config**. Harbor edits the config and keeps a
     `.before-harbor` backup.
   * **Anything else:** copy the setup line into the agent's environment.
3. **Copy AI Instructions** and paste them into the agent's system prompt, `CLAUDE.md` or `AGENTS.md`.
   They contain no secrets.
4. Tick the credentials this agent may use. A new agent can use nothing.
5. Restart the agent, then ask it to run `harbor doctor` and `harbor list`.

Can't give a tool a key? Use **Linked apps** instead (see the README).

## 4. Run commands with credentials

Pick the injection that fits the tool:

| Need | Use |
|---|---|
| sudo on a remote host | `harbor run --stdin AI-Server -- ssh server.local 'sudo -S -p "" uptime'` |
| ssh password login, `sudo -A` | `harbor run --askpass AI-Server -- ssh admin@server.local uptime` |
| password or user in an argument | `harbor run -- curl -u '{{AI-Router.user}}:{{AI-Router}}' https://router.lan/api` |
| API key in an environment variable | `harbor run --env API_TOKEN='{{AI-CloudAPI}}' -- ./deploy.sh` |

* `{{AI-X}}` is the secret and `{{AI-X.user}}` the username.
* Any secret that shows up in the output is replaced with `{{AI-X}}`.
* Prefer `--stdin`, `--askpass` or `--env` over `{{…}}` in arguments: arguments are visible in `ps`.

## 5. Scheduled jobs and services

Background jobs must never hang on a dialog. Add `--noninteractive`, and branch on the exit code:

```sh
harbor run --noninteractive --env API_TOKEN='{{AI-CloudAPI}}' -- ./nightly-sync.sh
case $? in
  77) echo "denied, keychain locked, or macOS would prompt" ;;
  69) echo "Credential Harbor isn't running" ;;
  64) echo "app too old for --noninteractive; update it" ;;
esac
```

**Give a service its own key file** instead of putting the key in its config:

1. **Agents → Add → Other**, name it (for example "Backup Service"), tick its credentials.
2. **Generate Key → Write Key File**. Harbor writes
   `/Users/Shared/CredentialHarbor/keys/backup-service.key` (0600, in a 0700 folder). It won't
   overwrite a file that belongs to another agent.
3. Have the job read the file at start:

```sh
HARBOR_AGENT_KEY="$(cat /Users/Shared/CredentialHarbor/keys/backup-service.key)" \
  harbor run --noninteractive --stdin AI-Server -- ssh server.local 'sudo -S -p "" ./backup.sh'
```

Run the job as the same user that owns the key folder. A job that runs before you log in fails with
69, because the app isn't running yet.

## 6. Agents in Docker

1. **Settings → Containers**: turn it on. Harbor also listens on `127.0.0.1:47821`.
2. Give the agent the **Hermes** (container) type, then **Generate Key → Write Key File**.
3. Mount the CLI folder and the key read-only (create the key file first):

```yaml
services:
  agent:
    volumes:
      - /Users/Shared/CredentialHarbor/bin:/opt/harbor:ro
      - /Users/Shared/CredentialHarbor/keys/hermes.key:/run/secrets/harbor_agent_key:ro
```

4. Inside the container: `python3 /opt/harbor/harbor-container doctor`.

## 7. Day-to-day: rotate, pause, revoke

* **Rotate a secret:** open the credential → **Edit** and enter the new secret (or username). Name, note and agent access stay the same.
* **Replace an agent's key:** **Replace Key** on the agent. Key files are rewritten in place, so a running
  container picks up the new one; config-based agents need the new key and a restart.
* **Stop one agent:** turn on its **Paused** switch (temporary), or untick its credentials (revoke).
* **Stop everything:** **Settings → Pause all**. Every call is denied; nothing is revoked.
* **See what happened:** **Activity** shows every harbor call that reaches the app (`run`, `ssh`, `script`,
  `list`, `check` and `doctor`, allowed or denied) with who asked, which credentials and the result or exit code.
  Log export sends the same events. `harbor help` and `harbor --version` never reach the app, so they aren't logged.
  **Export** on a filtered view offers that agent's rows or all rows, and the save panel names the scope and count
  first. The menu bar menu shows the last few requests. Secret values are never logged.
* **Quitting Harbor** cuts every agent off until it's running again.
* **Set up a second Mac:** see [8. Move to another Mac](#8-move-to-another-mac).

## 8. Move to another Mac

Harbor can carry its setup to another Mac in one small file. Passwords and agent keys never leave the Mac
they're on, so each Mac still approves its own credentials and makes its own keys.

0. Install the app there. If you can ssh to it as the user who'll run Harbor, `zsh deploy-mac.sh user@other-mac`
   copies your signed build into `~/Applications`, keeps the previous app in
   `~/Library/Application Support/CredentialHarbor-rollback/`, and opens it. It refuses any build not signed by
   your own Apple Development team. Copies over ssh aren't quarantined, so macOS opens it without a warning.
1. On this Mac: **Settings → Move to another Mac → Export Settings…**. It opens iCloud Drive's
   **Credential Harbor** folder and saves `Harbor settings.json`.
2. On the other Mac (installed by step 0 or section 1): **Settings → Import Settings…** and pick that file.
3. Harbor lists every change before applying it, access changes first ("Claude may now use AI-Server",
   an agent unpaused, Containers turning on, log export), and linked apps that arrive switched off. Click **Import** or **Cancel**.
4. Add or approve the credentials on the new Mac, then **Generate Key** for each agent and give it to the agent.
   With a Developer ID build, credentials you set to **Sync with iCloud Keychain** arrive on their own.

**What the file holds**

| Included | Never included |
|---|---|
| Agents: name, type, credentials it may use (by name), paused, linked app paths | Secrets and passwords |
| Credential notes | Credential usernames |
| Pause all, notifications, activity retention, theme, Containers on/off | Agent keys (or their hashes) and key files |
| Log export: type, URL, credential name (1.7) | |
| | The iCloud backup switch and which Mac this one follows: they belong to each Mac (1.7) |
| | Health-check commands (Harbor runs them with the secret, so a file could run code) |
| | Activity log and last-used times |

**Automatic iCloud backup (1.7).** **Settings → iCloud backup** writes the same file to
`iCloud Drive/Credential Harbor/Backups/<Mac name>.json` a few seconds after each change. It's on by default and
one switch turns it off. That switch belongs to each Mac: restoring or following never changes it. **Restore from
iCloud…** lists your Macs; pick one and Harbor lists the changes as in step 3. On a Mac where nothing is set up yet,
Harbor offers this the first time you open its window.

If two Macs have the same name, the second one's file gets a short code: `Name (1a2b3c).json`.

**Follow a Mac (1.7).** Leave **Keep following <Mac>** ticked when you import from another Mac's backup, and this Mac
keeps up with it (it looks every 30 seconds):

| Updates on its own | Waits for **Review… → Apply** |
|---|---|
| Notes, theme, notifications, longer activity retention | New agents, agent type, credentials added or removed, pausing and unpausing |
| Linked apps, which arrive not turned on | Pause all, Containers, log export |
| | Shorter activity retention (it deletes older activity) |

Only what changed on the followed Mac carries over, so anything you set differently here stays. **Skip These Changes**
leaves this Mac as it is and doesn't ask about them again; **Later** keeps them waiting. If something changes while
you read the list, Harbor applies nothing and shows **Show Current Changes**. To stop, use **Stop Following**, or import from
that Mac again with **Keep following** unticked. An agent removed on the followed
Mac isn't removed here. Following is one way, and this Mac keeps writing its own backup. **Settings → iCloud backup**
shows **Following: <Mac>** with **Stop Following**.

**How import merges:** agents are matched by name and take the file's settings; agents only on the importing
Mac are kept; a new agent arrives with no key. Linked apps from the file arrive **switched off**, even on the Mac
the backup came from: the agent's page shows them as **Not turned on**, with **Turn On** (only if that app is on this Mac) and **Remove**. This Mac's own linked apps stay.
A credential an agent may use but this Mac doesn't have yet is refused as "not approved" until you add it. Harbor refuses a file that isn't a Harbor settings file, or that
names an invalid credential, a relative app path or an out-of-range retention.

The file isn't secret, but it shows which credentials exist, who may use them, and your notes. iCloud Drive
isn't end-to-end encrypted unless Advanced Data Protection is on, so keep secrets out of notes (they never
belong there anyway).

**Syncing secrets (Developer ID builds only).** On a credential's page, turn on **Sync with iCloud Keychain**.
The secret syncs to every Mac on your Apple Account that runs a Harbor signed by your team; no other app can
read it. Agent access still comes from each Mac's own settings. Replacing or revoking a synced credential
changes it on every Mac. Passwords you keep in Apple's Passwords app can't be read by Harbor (Apple keeps those
from other apps), so add them to Harbor once and sync them from there.

## 9. Troubleshooting

Start with `harbor doctor`: it says which of these it is.

| Symptom | Cause | Fix |
|---|---|---|
| exit 69 | app not running | open it from the menu bar or Spotlight; turn on launch at login |
| exit 69 inside an agent only | the agent's sandbox blocks local sockets | allow `/Users/Shared/CredentialHarbor/harbor.sock` (Codex: see the README's allow rules) |
| exit 77 | agent paused, credential not ticked, Pause all on, or keychain locked | check the agent in Harbor; with `--noninteractive`, also any case that would need a dialog |
| exit 64 | the app is older than the CLI | rebuild and reinstall the app |
| macOS asks for Keychain access after every rebuild | app signed ad hoc | sign with an Apple Development certificate |
| container: connection refused | Settings → Containers is off | turn it on |
| container: key path is a directory | Docker created it before the key file existed | delete it, **Write Key File**, recreate the container |
| "Move N credentials to Harbor's new keychain" | you switched to a Developer ID build | click **Move Now** and allow each macOS prompt once |
| "N old login-keychain copies left from before 1.6" | rollback copies kept after **Move Now** | once 1.6 works for you, click **Remove Old Copies** |
| Harbor doesn't start at login after an update | the app's bundle ID changed | turn **Launch at login** on again in Settings |

## 10. Developer ID setup (paid account)

Only needed for iCloud Keychain sync and notarized installs. Everything else works with a free Apple ID.

1. Join the [Apple Developer Program](https://developer.apple.com/programs/). In Xcode → Settings → Accounts
   your team should then show without "(Personal Team)".
2. **Certificate:** Xcode → Settings → Accounts → **Manage Certificates… → + → Developer ID Application**.
   If Xcode won't create it, make it at developer.apple.com → Certificates and double-click the download.
3. **App ID:** developer.apple.com → Identifiers → **+** → App IDs → App, explicit bundle ID such as
   `com.example.credentialharbor`. No capabilities needed: keychain sharing within your team comes with it.
4. **Profile:** Profiles → **+** → Distribution → **Developer ID**, pick that App ID and certificate, download it,
   and save it as `signing/<anything>.provisionprofile` in this folder (`signing/` is git-ignored).
5. `zsh build-app.sh --install`. The first build asks to let codesign use the new key: choose **Always Allow**.
6. Open Harbor, click **Move Now** on the Credentials page, and allow each prompt once. Turn **Launch at login**
   back on (the bundle ID changed).
7. Optional, to notarize: create an app-specific password at account.apple.com, run
   `xcrun notarytool store-credentials harbor-notary --apple-id <you> --team-id <team>`, then build with
   `--notarize`.

The app's identity is your team, not one certificate, so renewing the certificate never prompts again.
