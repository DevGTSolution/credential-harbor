#!/bin/zsh
# Jamf Pro policy script: install or update Credential Harbor in /Applications.
# Runs as root. Parameters (Jamf passes $1-$3 itself):
#   $4  HTTPS URL of "Credential Harbor.zip", or a local path to it (e.g. dropped by a Jamf package)
#       (made with: ditto -c -k --keepParent "Credential Harbor.app" "Credential Harbor.zip")
#   $5  SHA-256 of that zip (required: the download is refused if it doesn't match)
#   $6  Team ID the app must be signed by (default WEL9V33A23)
# Exit codes: 0 installed or already current, 1 bad parameters, 2 download/hash failed,
#             3 signature check failed, 4 install failed.
# Never creates /Users/Shared/CredentialHarbor: the app does that on first launch as the logged-in
# user, and refuses the folder if root (or anyone else) owns it.
set -u
URL=${4:-} SHA=${5:-} TEAM=${6:-WEL9V33A23}
DEST=${HARBOR_DEST:-"/Applications/Credential Harbor.app"}  # override only for testing
log() { print "credential-harbor: $*"; }
[[ ($URL == https://* || $URL == /*) && $SHA =~ ^[0-9a-f]{64}$ ]] || { log "set \$4 to an https URL or a full path, and \$5 to the zip's SHA-256"; exit 1; }

WORK=$(mktemp -d /private/tmp/credential-harbor.XXXXXX) || exit 4
trap 'rm -rf "$WORK"' EXIT
if [[ $URL == /* ]]; then cp "$URL" "$WORK/app.zip" || { log "can't read $URL"; exit 2; }
else curl -fsSL --proto '=https' --retry 3 -o "$WORK/app.zip" "$URL" || { log "download failed"; exit 2; }; fi
GOT=$(shasum -a 256 "$WORK/app.zip" | cut -c1-64)
[[ $GOT == $SHA ]] || { log "SHA-256 mismatch (got $GOT)"; exit 2; }
ditto -x -k "$WORK/app.zip" "$WORK/x" || { log "unzip failed"; exit 2; }
NEW="$WORK/x/Credential Harbor.app"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$NEW/Contents/Info.plist" 2>/dev/null)
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$NEW/Contents/Info.plist" 2>/dev/null)
REQ="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\" and identifier \"$BUNDLE_ID\""
codesign --verify --strict --deep -R="$REQ" "$NEW" || { log "not signed by team $TEAM; refusing"; exit 3; }

if [[ -d $DEST ]] && [[ $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$DEST/Contents/Info.plist" 2>/dev/null) == $VERSION ]] \
   && codesign --verify --strict -R="$REQ" "$DEST" 2>/dev/null; then
  log "build $VERSION already installed"; exit 0
fi

# The logged-in user, if any: Harbor runs in their session, never as root.
USER_NAME=$(stat -f %Su /dev/console)
[[ $USER_NAME == root || $USER_NAME == loginwindow ]] && USER_NAME=""
as_user() { [[ -n $USER_NAME ]] && launchctl asuser "$(id -u "$USER_NAME")" sudo -u "$USER_NAME" "$@"; }

WAS_RUNNING=false
if pgrep -x CredentialHarbor >/dev/null; then
  WAS_RUNNING=true
  as_user osascript -e 'quit app "Credential Harbor"' 2>/dev/null || pkill -x CredentialHarbor
  for _ in {1..20}; do pgrep -x CredentialHarbor >/dev/null || break; sleep 0.5; done
  pkill -x CredentialHarbor 2>/dev/null
fi

ROLLBACK=${HARBOR_ROLLBACK:-"/Library/Application Support/CredentialHarbor-rollback"}
BACK="$ROLLBACK/$(date -u +%Y%m%dT%H%M%SZ)"
if [[ -d $DEST ]]; then
  mkdir -p "$BACK" && mv "$DEST" "$BACK/" && log "previous app kept in $BACK"
  for old in "$ROLLBACK"/*(N/On[4,-1]); do rm -rf "$old"; done  # keep the newest 3
fi
# A per-user copy (e.g. from deploy-mac.sh) would leave two Harbors for macOS to choose from.
if [[ -n $USER_NAME && -z ${HARBOR_DEST:-} ]]; then
  OLD_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')
  if [[ -d "$OLD_HOME/Applications/Credential Harbor.app" ]]; then
    mkdir -p "$BACK"
    mv "$OLD_HOME/Applications/Credential Harbor.app" "$BACK/Credential Harbor (user copy).app" && log "moved $USER_NAME's ~/Applications copy to $BACK"
  fi
fi
# Rollback copies stay registered with Launch Services, so opening Harbor by name or bundle ID (or a login item)
# could start one. Unregister every kept copy for the logged-in user; they still open by path if needed.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [[ -n $USER_NAME ]]; then
  USER_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')
  for app in "$ROLLBACK"/*/*.app(N/) "$USER_HOME/Library/Application Support/CredentialHarbor-rollback"/*/*.app(N/); do
    as_user "$LSREGISTER" -u "$app" 2>/dev/null && log "unregistered rollback copy $app"
  done
fi
ditto "$NEW" "$DEST" || { log "copy into $DEST failed"; exit 4; }
(( EUID == 0 )) && chown -R root:wheel "$DEST" && chmod -R go-w "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
codesign --verify --strict -R="$REQ" "$DEST" || { log "installed copy failed its signature check"; exit 4; }
log "installed build $VERSION ($BUNDLE_ID)"

# Start it for the logged-in user (this also installs the harbor CLI under /Users/Shared/CredentialHarbor).
if [[ -n $USER_NAME ]]; then
  HOME_DIR=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')
  as_user mkdir -p "$HOME_DIR/.local/bin" && as_user ln -sf /Users/Shared/CredentialHarbor/bin/harbor "$HOME_DIR/.local/bin/harbor"
  as_user open -gj "$DEST" && log "started for $USER_NAME (was running: $WAS_RUNNING)"
else
  log "nobody logged in; Harbor starts when the user opens it"
fi
exit 0
