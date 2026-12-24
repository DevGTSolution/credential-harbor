#!/bin/zsh
# zsh build-app.sh            build dist/Credential Harbor.app (app + bundled harbor CLI)
# zsh build-app.sh --install  also copy to ~/Applications and link ~/.local/bin/harbor
# zsh build-app.sh --notarize also notarize and staple the app. Uses the Harbor credential named in
#                             HARBOR_NOTARY_CREDENTIAL (Apple ID as its username, app-specific password as its
#                             secret) if set, else the keychain profile from `xcrun notarytool store-credentials harbor-notary`
# zsh build-app.sh --pkg      also build dist/CredentialHarbor-<version>.pkg for Jamf: signed Developer ID
#                             Installer, notarized and stapled (implies --notarize)
# With a Developer ID profile in signing/*.provisionprofile (paid Apple Developer Program), the app
# takes the profile's bundle ID, is signed Developer ID with the hardened runtime, and keeps
# credentials in the data-protection keychain (iCloud Keychain sync available). Without one:
# Keychain ties "Always Allow" to a Team ID when the app has one, otherwise to the exact build.
# So: sign with an "Apple Development" identity (free Apple ID in Xcode → Settings → Accounts)
# when present and rebuilds never re-prompt; otherwise ad-hoc, and macOS asks once per
# credential after each rebuild. (A self-signed cert has no Team ID, so it doesn't help.)
set -eu
cd "${0:A:h}"
VERSION=${HARBOR_VERSION:-1.7.0} BUILD=${HARBOR_BUILD:-179}  # must go up with every package handed out (178 was the last test build)
[[ " $* " == *" --pkg "* ]] && set -- "$@" --notarize
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
swift build -c release --product CredentialHarbor
# The CLI is a bare executable: link a small Info.plist into it so `harbor --version` and help show the build.
mkdir -p dist
cat > dist/harbor-cli-info.plist <<CLIPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>harbor</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
</dict></plist>
CLIPLIST
swift build -c release --product harbor -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/dist/harbor-cli-info.plist"
BIN=$(swift build -c release --show-bin-path)
APP="dist/Credential Harbor.app"
mkdir -p dist
PROFILE=(signing/*.provisionprofile(N))
BUNDLE_ID=local.credentialharbor SIGN_FLAGS=() ENTITLEMENTS=""
if (( $#PROFILE )); then
  security cms -D -i "$PROFILE[1]" > dist/profile.plist
  APP_ID=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' dist/profile.plist)
  TEAM_ID=${APP_ID%%.*} BUNDLE_ID=${APP_ID#*.}
  ENTITLEMENTS=dist/entitlements.plist
  cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.application-identifier</key><string>$APP_ID</string>
<key>com.apple.developer.team-identifier</key><string>$TEAM_ID</string>
<key>keychain-access-groups</key><array><string>$APP_ID</string></array>
</dict></plist>
ENT
  SIGN_FLAGS=(--options runtime --timestamp)
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/CredentialHarbor" "$BIN/harbor" "$APP/Contents/MacOS/"
cp Resources/logo.png Resources/AppIcon.icns Clients/harbor-container Clients/harbor.py "$APP/Contents/Resources/"
(( $#PROFILE )) && cp "$PROFILE[1]" "$APP/Contents/embedded.provisionprofile"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CredentialHarbor</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>Credential Harbor</string>
<key>CFBundleDisplayName</key><string>Credential Harbor</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
KIND="Apple Development"
(( $#PROFILE )) && KIND="Developer ID Application"
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | /usr/bin/grep -o "\"$KIND: [^\"]*\"" | head -1 | tr -d '"')
if [[ -z "$IDENTITY" ]]; then
  (( $#PROFILE )) && { echo "signing/ has a profile but no $KIND certificate is in the keychain"; exit 1; }
  IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" "${SIGN_FLAGS[@]}" --identifier "$BUNDLE_ID.cli" "$APP/Contents/MacOS/harbor"
codesign --force --sign "$IDENTITY" "${SIGN_FLAGS[@]}" ${ENTITLEMENTS:+--entitlements} ${ENTITLEMENTS:+"$ENTITLEMENTS"} --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict "$APP"
echo "Signed $BUNDLE_ID with: $IDENTITY"
notarize() {  # $1: zip or pkg to submit; fails unless Apple accepts it
  local out
  if [[ -n ${HARBOR_NOTARY_CREDENTIAL:-} ]]; then
    out=$(/Users/Shared/CredentialHarbor/bin/harbor run -- xcrun notarytool submit "$1" --apple-id "{{$HARBOR_NOTARY_CREDENTIAL.user}}" \
          --password "{{$HARBOR_NOTARY_CREDENTIAL}}" --team-id "$TEAM_ID" --wait 2>&1) || true
  else
    out=$(xcrun notarytool submit "$1" --keychain-profile harbor-notary --wait 2>&1) || true
  fi
  [[ $out == *"status: Accepted"* ]] || { print -r -- "$out"; echo "Apple did not accept $1"; exit 1; }
  print -r -- "$out" | tail -2
}
if [[ " $* " == *" --notarize "* ]]; then
  (( $#PROFILE )) || { echo "--notarize and --pkg need a Developer ID profile in signing/"; exit 1; }
  ditto -c -k --keepParent "$APP" dist/notarize.zip
  notarize dist/notarize.zip
  xcrun stapler staple "$APP"
  rm -f dist/notarize.zip
fi
if [[ " $* " == *" --pkg "* ]]; then
  # Payload: the app zip in Harbor's payload folder. postinstall runs jamf/install-credential-harbor.sh on it, which
  # checks the hash and team, keeps a rollback copy, installs to /Applications and starts Harbor as the logged-in user.
  INSTALLER=$(security find-identity -v 2>/dev/null | /usr/bin/grep -o "\"Developer ID Installer: [^\"]*($TEAM_ID)\"" | head -1 | tr -d '"')
  [[ -n $INSTALLER ]] || { echo "No Developer ID Installer certificate for $TEAM_ID in the keychain"; exit 1; }
  P=dist/pkg-build
  rm -rf "$P"; mkdir -p "$P/payload" "$P/scripts"
  ditto -c -k --norsrc --keepParent "$APP" "$P/payload/Credential Harbor.zip"
  SHA=$(shasum -a 256 "$P/payload/Credential Harbor.zip" | cut -c1-64)
  cp jamf/install-credential-harbor.sh "$P/scripts/"
  cat > "$P/scripts/postinstall" <<POST
#!/bin/zsh
# Credential Harbor $VERSION: install the app from the zip this package placed.
ZIP="\${3%/}/Library/Application Support/CredentialHarbor/payload/Credential Harbor.zip"
exec /bin/zsh "\${0:A:h}/install-credential-harbor.sh" "\$1" "\$2" "\$3" "\$ZIP" $SHA $TEAM_ID
POST
  chmod 755 "$P/scripts/postinstall" "$P/scripts/install-credential-harbor.sh"
  PKG="dist/CredentialHarbor-$VERSION.pkg"
  pkgbuild --root "$P/payload" --scripts "$P/scripts" --ownership recommended --identifier "$BUNDLE_ID.pkg" --version "$VERSION" \
    --install-location "/Library/Application Support/CredentialHarbor/payload" "$P/component.pkg" >/dev/null
  productbuild --package "$P/component.pkg" --identifier "$BUNDLE_ID.pkg" --version "$VERSION" --sign "$INSTALLER" --timestamp "$PKG" >/dev/null
  rm -rf "$P"
  notarize "$PKG"
  xcrun stapler staple "$PKG" >/dev/null
  spctl -a -t install "$PKG"
  echo "Built $PKG (sha256 $(shasum -a 256 "$PKG" | cut -c1-64))"
fi
if [[ " $* " == *" --install "* ]]; then
  osascript -e 'quit app "Credential Harbor"' 2>/dev/null || true
  rm -rf "$HOME/Applications/Credential Harbor.app"
  mkdir -p "$HOME/Applications" "$HOME/.local/bin"
  cp -R "$APP" "$HOME/Applications/"
  ln -sf /Users/Shared/CredentialHarbor/bin/harbor "$HOME/.local/bin/harbor"
  echo "Installed ~/Applications/Credential Harbor.app; it installs the CLI to /Users/Shared/CredentialHarbor/bin on launch"
else
  echo "Built $APP"
fi
