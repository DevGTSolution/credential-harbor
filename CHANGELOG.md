# Changelog

## 1.7.0
* **Safer output and reviews.**
  * **Redaction** now also masks secrets that span lines, each line of a multi-line secret, and base64 (also inside
    a Basic auth header or wrapped over lines), hex, URL-encoded and JSON-escaped forms, on the Mac and in
    `harbor-container`. Binary output passes through unchanged, and prompts without a line break show at once. The
    README says what is and isn't masked.
  * **Follow reviews can't go stale.** Apply and Skip read the followed Mac's backup again and go ahead only if the list
    you read is still the whole list. Otherwise the sheet says so and offers the current one. Import does the same.
  * Importing again from a Mac you follow with **Keep following** unticked stops following it.
  * Two Macs with the same name each get their own backup file (the second is `Name (1a2b3c).json`), and following stops
    taking changes if its file starts coming from a different Mac.
  * VoiceOver says On or Off for every switch, and the Sync choice no longer repeats itself.
* **Follow a Mac.** After **Restore from iCloud…**, or the first time Harbor opens on a new Mac, this Mac can keep
  following the one it was set up from. Notes, theme, notifications and longer retention update on their own. Anything
  that changes access (agents, credentials, pausing, Containers, log export) or deletes activity waits for
  **Review… → Apply**. Linked apps still arrive not turned on. One way; each Mac keeps its own backup and backup switch.
* A linked app from a backup reads "Not turned on. Added from a backup…" instead of claiming it came from another Mac.
* **Closer to Apple's design guidelines.**
  * Sheets use the theme's colors, and the agent type, Keep activity for and Sign in with menus line up.
  * Standard menus and shortcuts: Settings ⌘, · New Credential ⌘N · New Agent ⇧⌘N · Find ⌘F · pages ⌘1–4 · Help.
    Escape cancels every sheet; the arrow keys move through the credential and agent lists.
  * New **System** theme: Mac colors, your accent color, and light or dark with the Mac. Harbor stays the default.
  * VoiceOver names every switch, icon button and status; health checks show a symbol, not only a colored dot. Error,
    accent and status text in the other themes now has at least 4.5:1 contrast.
  * One highlighted button per area; the rest are standard Mac buttons, and disabled ones look disabled. Buttons and
    menu items use title-style capitals. Switch labels no longer change when you flip them.
  * Revoke and Remove say what happens before you confirm. Import shows its changes in a scrolling sheet, not an alert.
  * macOS asks about notifications when the window first opens, not at login. The menu bar icon changes when Harbor
    isn't serving agents.
* **Smaller fixes.**
  * `harbor --version` (also `-V`, `version`) prints version and build; `harbor help` starts with the same line.
    The CLI now carries its own Info.plist (linked into `__TEXT,__info_plist` by `build-app.sh`).
  * One serving copy only: a second copy opened fast (`open -n`) reads the serving copy's process ID right after
    connecting (it read 0 once the peer had closed), raises that copy and quits before showing any window. Nothing
    shows "pid 0" any more; an unknown ID reads "pid unknown", and the other-copies list shows path and pid.
  * `python3 harbor.py --help` explains that it is a module and how to import it (exit 0); an unknown argument exits 64.
  * The Add credential sheet has the health-check command, Host and a "This Mac only (default)" sync choice before Save.
  * An agent with a linked app and no key reads "Linked via Terminal.app · N credentials"; its key card says a key is
    optional. `harbor help` no longer says a key is required.
  * `list`, `check` and `doctor` are logged (Activity, macOS log and log export) with what was listed or checked;
    Activity, Settings and the guide say exactly what is audited.
  * Activity export: with an agent filter, **Export** offers that agent's rows or all rows; the save panel states the
    scope and count, names the file after it and opens in Downloads, not the iCloud backup folder.
  * Smaller: banners clear after 12 s or on leaving the page; **Add agent** reuses an untouched "New agent" (else
    "New agent 2" …); a username-only edit shows "username changed <date>"; switching log export type clears the
    old URL, sign-in and status; send errors no longer end "server..".
* **iCloud backup.** Settings → iCloud backup saves agents, which credentials each may use, notes, settings and
  log export to `iCloud Drive/Credential Harbor/Backups/<Mac name>.json` a few seconds after each change, one file
  per Mac. On by default; one switch turns it off. Passwords, usernames, agent keys, health-check commands and
  activity are never in it; passwords stay in the Keychain. **Restore from iCloud…** picks a Mac's backup and lists
  every change before applying it. Nothing is written when iCloud Drive is off, and the card says so.
* **Linked apps never take effect from a file.** Harbor trusts a linked app by its path, and the same path can hold
  a different app on another Mac. So linked apps from a backup or an imported settings file arrive switched off,
  shown on the agent's page with **Turn On** and **Remove**; this Mac's own links are never replaced or unlinked by
  an import. (1.5 and 1.6 imported them already switched on.)
* Settings files now carry log export (type, URL, and the credential's name, never its secret). Files from 1.5/1.6
  still import and leave log export as it is.
* **Linked apps work from ordinary terminal shells.** Harbor reads each parent process with the short BSD record
  (`PROC_PIDT_SHORTBSDINFO`) instead of the full one. The full record is refused (EPERM) for the root-owned
  `/usr/bin/login` that Terminal and Rex put between the app and its shell, so a call from an ordinary Rex or
  Terminal shell stopped there and was refused as "No HARBOR_AGENT_KEY". The walk also stops on a loop, an exited
  process or a short record, still at 32 levels.
* **Clearer refusals.** "Harbor couldn't finish checking which app started this command" (with the process ID and
  errno where the check stopped) is now separate from "isn't linked to an agent", and a keyless TCP caller is told
  a key is required. Keys, linked apps, grants and script locks decide exactly as before; a wrong key is still refused.
* **`harbor script --check FILE`.** Asks Harbor whether that exact script, as it is now, may use the credentials its
  `# harbor:` lines name: agent, grants and script approval. No secret is read and the script is not run. Needs this
  app (exit 64 on an older one). `harbor doctor` remains the connection and key check.
* **Edit a credential.** An **Edit** button on the credential page changes the username and/or the secret (leave the
  secret empty to keep it), then reruns its health check. It replaces the Replace secret card.
* **Health check examples.** An **Examples** menu fills in a ready check: SSH, SSH + sudo, Mac password, basic auth,
  Bearer token, OAuth client ID + secret (e.g. Jamf Pro), GitHub, Docker registry, PostgreSQL.
  A **Host** field next to it reaches the command as `$HARBOR_HOST`, so the examples need no editing.
* **No smart quotes in Harbor.** Curly quotes, smart dashes and text replacement are off in every box; they broke
  pasted commands.
* The New credential sheet says why a name can't be saved (letters, numbers, `-` and `_` only).
* **Bigger Note and Health check boxes.** Both take several lines (Return adds a line), wrap and grow up to about 12
  lines, so a multi-line `curl` with `\` continuations is readable. The New credential sheet uses the same note box.
  `harbor list` joins a multi-line note with " / " so each credential stays on one line.
* **Faster with busy agents.** The activity log is written in the background at most every 2 seconds, instead of on
  every request and every keystroke (it was rewriting several MB each time). Same file format as 1.6.
* **Log export.** Settings → Log export sends every call to Loki, a JSON webhook or syslog. Loki and webhook events
  wait on disk while the server is down and are retried every 30 s; an optional Harbor credential signs in. Every call
  also goes to the macOS log (subsystem `com.devgtsolution.credentialharbor`; command text is marked private).
* **Scripts.** `harbor script FILE` runs a script with the options on its `# harbor:` lines (zsh, bash, Python, …).
  **Lock to scripts** limits a credential to approved scripts: an edited script is refused until approved again.
  Also `harbor ssh AI-X host 'cmd'`, `harbor check AI-X`, `harbor completion zsh`, and `harbor.py` for Python
  (installed next to the CLI).
* **One Harbor at a time.** A second launch (login item, Finder, `open`, an older CLI) no longer takes the socket
  from the running copy: it brings that copy forward and quits. The running app warns when another copy (e.g. an old
  rollback copy started at login) is running or took the socket, with **Quit Other Copies**. The CLI now starts the
  exact app that installed it instead of any registered copy with that name.
* `build-app.sh --pkg` builds a signed, notarized Jamf package; `HARBOR_NOTARY_CREDENTIAL=AI-…` notarizes through
  Harbor. The Jamf install script is now in `jamf/`.
  The installer unregisters the rollback copies it keeps, so macOS can't start one by name or at login.

## 1.6.4
* **Fixes a freeze on the Agents page.** An agent's *Recent activity* card drew every event that agent had
  (up to 10,000) instead of the last 5, and redrew them on every broker request, so a busy agent hung the app.

## 1.6.3
* **Saving a credential updates it in place.** Add and Replace now update the existing Keychain item and only add a
  new one when none exists. A failed update is reported and never falls back to deleting the existing item; if
  another writer creates the item at the same moment, the update is retried once.
* New `VaultWriteTests` (run with `swift test`) cover the write path with injected Keychain calls, so they never
  touch a real keychain.

## 1.6.2 (important fix: update now if you use a Developer ID build)
* **Fixes data loss in Developer ID builds of 1.6.0 and 1.6.1.** In an entitled build, a keychain query that
  doesn't name a keychain matches both the login and the data-protection keychain. So **Remove old copies**
  deleted every credential not set to sync, and **Add** / **Replace** of an unsynced credential deleted the copy it
  had just saved. Every login-keychain query now names that keychain. Free-account builds were not affected.
* `tools/vault-check/run.sh` runs the keychain code entitled against a dummy credential; run it before shipping
  keychain changes (unit tests run unentitled and can't reach the data-protection keychain).

## 1.6.1
* **Search** on the Credentials page: filters by name, username and note (and Keychain items found by Scan).
* **Remove old copies:** after moving to the 1.6 keychain, removes the login-keychain copies kept for rollback
  (only ones whose credential already has its new copy).
* When a Mac holds both a synced and a local copy of a credential, Harbor uses the synced one everywhere.

## 1.6.0
* **iCloud Keychain sync, per credential** (Developer ID builds): a **Sync with iCloud Keychain** switch on each
  credential. Only builds signed by your team can read synced copies.
* Developer ID builds keep Harbor's copies in the data-protection keychain: no more Keychain prompts, even after
  rebuilds or certificate renewals. **Move now** moves existing credentials once (old copies kept for rollback).
* `build-app.sh` signs Developer ID with the hardened runtime when `signing/` has a profile; `--notarize` notarizes.
  Free-account builds work as before.
* `deploy-mac.sh [user@]host …` installs the signed build on other Macs over ssh, refusing builds not signed by your team.

## 1.5.0
* **Move to another Mac:** Settings → Export settings… / Import settings…, through iCloud Drive by default.
  Import lists every change first. No secrets, usernames, agent keys or health-check commands travel.
  See the [guide](docs/guide.md#8-move-to-another-mac).
* **Security:** Harbor refuses its shared folders (`/Users/Shared/CredentialHarbor`, `bin`, `keys`) when
  another account created them first, since whoever owns them controls the CLI and socket agents use.

## 1.4.2
* **Copy name:** a copy button next to a credential's name, and **Copy name** when you right-click it in
  the list, for telling an AI which credential to use. Copies the name only, never the secret.

## 1.4.1
* Menu bar mode: starts in the background with a menu bar icon.
* `harbor run --noninteractive` for scheduled jobs: never shows a dialog, exits 77 instead.
* Service key files: **Write key file** for Other agents.
* **Replace secret** and **Replace key** for rotation.
