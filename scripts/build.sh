#!/bin/bash
# Builds Voilà.app into ./build.
#   --install  copy it to ~/Applications and launch it
#   --release  universal binary (Apple Silicon + Intel) signed with a secure timestamp (for distribution)
#   --appstore  the Mac App Store variant, in ./build/appstore: sandboxed
#               (Resources/Voila-AppStore.entitlements) and without Sparkle, since the store
#               delivers updates. Alone, a copy signed like a normal build, to try the sandbox on
#               this Mac. With --release, the upload: signed with Apple Distribution, the
#               provisioning profile embedded, wrapped in dist/Voila-<version>-appstore.pkg.
#               That copy only runs once installed by the App Store or TestFlight.
#               $APPSTORE_PROFILE names the profile (default: the installed one for this app).
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=0; RELEASE=0; APPSTORE=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --release) RELEASE=1 ;;
    --appstore) APPSTORE=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done
if [ $APPSTORE = 1 ] && [ $INSTALL = 1 ]; then
  echo "--install is for the direct build: it would replace your Voilà with the sandboxed one" >&2; exit 1
fi

if [ $RELEASE = 1 ]; then ARCHS=(--arch arm64 --arch x86_64); else ARCHS=(--arch arm64); fi

if [ $APPSTORE = 1 ]; then
  # Its own build folder: the two variants compile with different settings (Package.swift).
  export VOILA_APPSTORE=1
  APP="build/appstore/Voilà.app"
  SWIFT_BUILD=(swift build -c release "${ARCHS[@]}" --scratch-path .build/appstore)
else
  APP="build/Voilà.app"
  SWIFT_BUILD=(swift build -c release "${ARCHS[@]}")
fi
echo "▸ Compiling (release, ${ARCHS[*]}$([ $APPSTORE = 1 ] && echo ", App Store"))…"
"${SWIFT_BUILD[@]}"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$("${SWIFT_BUILD[@]}" --show-bin-path)"
cp "$BIN/Voila" "$APP/Contents/MacOS/Voila"
# Universal builds come with a second library search path (Contents/lib) that the app never
# uses: only Contents/Frameworks may supply a library.
if [[ "$(otool -l "$APP/Contents/MacOS/Voila")" == *"@executable_path/../lib "* ]]; then
  install_name_tool -delete_rpath @executable_path/../lib "$APP/Contents/MacOS/Voila"
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
if [ $APPSTORE = 1 ]; then
  # No updater: its settings go, and the store is told the app only uses HTTPS (no export paperwork).
  for key in SUAutomaticallyUpdate SUEnableAutomaticChecks SUFeedURL SUPublicEDKey SUScheduledCheckInterval SUVerifyUpdateBeforeExtraction; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$APP/Contents/Info.plist"
  done
  /usr/libexec/PlistBuddy -c "Add :ITSAppUsesNonExemptEncryption bool false" "$APP/Contents/Info.plist"
else
  # Sparkle (auto-updates) is loaded from Contents/Frameworks (rpath @executable_path/../Frameworks).
  mkdir -p "$APP/Contents/Frameworks"
  ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
fi

# Anonymous usage statistics (PostHog): the project key comes from PostHogKey.txt (git-ignored)
# or $POSTHOG_KEY. Without one, the app sends nothing and hides the switch.
POSTHOG_KEY="${POSTHOG_KEY:-$(cat PostHogKey.txt 2>/dev/null | tr -d '[:space:]' || true)}"
if [ -n "$POSTHOG_KEY" ]; then
  /usr/libexec/PlistBuddy -c "Add :PostHogKey string $POSTHOG_KEY" "$APP/Contents/Info.plist"
fi

# The icon is an Icon Composer file (assets/logo/AppIcon.icon): macOS draws its Default, Dark,
# Clear and Tinted styles from the same layers. actool compiles it into Assets.car, plus a flat
# AppIcon.icns for older systems and the DMG. Compiled again only when the icon changes.
ICON=assets/logo/AppIcon.icon
if [ ! -f build/icon/Assets.car ] || [ -n "$(find "$ICON" -newer build/icon/Assets.car -print -quit)" ]; then
  echo "▸ Compiling icon"
  rm -rf build/icon && mkdir -p build/icon
  xcrun actool "$ICON" --compile build/icon --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 26.0 --output-partial-info-plist build/icon/partial.plist >/dev/null
  cp build/icon/AppIcon.icns build/AppIcon.icns
fi
cp build/icon/Assets.car "$APP/Contents/Resources/Assets.car"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Embed the Google OAuth client so users only click "Connect". The JSON stays out of git.
OAUTH_JSON="${GOOGLE_OAUTH_JSON:-GoogleOAuthClient.json}"
if [ -f "$OAUTH_JSON" ]; then
  python3 - "$OAUTH_JSON" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
c = d.get("installed", d)
assert c.get("client_id") and c.get("client_secret"), "client_id/client_secret missing"
assert "web" not in d, "This is a Web client; create a 'Desktop app' OAuth client instead"
PY
  cp "$OAUTH_JSON" "$APP/Contents/Resources/GoogleOAuthClient.json"
  # Your copy may be private to you (rw-------); the one in the app is read by whoever runs
  # it, and the App Store refuses a package with a file that only its owner can read.
  chmod 644 "$APP/Contents/Resources/GoogleOAuthClient.json"
  echo "▸ Embedded Google OAuth client from $OAUTH_JSON"
else
  echo "▸ No $OAUTH_JSON found. Users will be asked for a Client ID and secret"
fi

if [ $APPSTORE = 1 ] && [ $RELEASE = 1 ]; then
  # The upload. The store wants the app signed with Apple Distribution, a provisioning profile
  # for this bundle id inside it, and the profile's app and team ids among the entitlements.
  BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" Resources/Info.plist)
  VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
  IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Distribution|3rd Party Mac Developer Application/ {print $2; exit}')}"
  INSTALLER_IDENTITY="${INSTALLER_IDENTITY:-$(security find-identity -v | awk -F'"' '/3rd Party Mac Developer Installer|Mac Installer Distribution/ {print $2; exit}')}"
  [ -n "$IDENTITY" ] || { echo "An Apple Distribution identity is required for --appstore --release" >&2; exit 1; }
  [ -n "$INSTALLER_IDENTITY" ] || { echo "A Mac Installer Distribution identity is required for --appstore --release" >&2; exit 1; }

  mkdir -p build/appstore
  PROFILE="${APPSTORE_PROFILE:-}"; APP_ID=""
  if [ -n "$PROFILE" ]; then
    security cms -D -i "$PROFILE" -o build/appstore/profile.plist
    APP_ID=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" build/appstore/profile.plist)
  else
    # A Mac App Store profile lists no devices; development and Developer ID ones are skipped.
    for candidate in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.provisionprofile \
                     "$HOME/Library/MobileDevice/Provisioning Profiles"/*.provisionprofile; do
      [ -f "$candidate" ] || continue
      security cms -D -i "$candidate" -o build/appstore/profile.plist 2>/dev/null || continue
      id=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" build/appstore/profile.plist 2>/dev/null || true)
      [[ "$id" == *".$BUNDLE_ID" ]] || continue
      /usr/libexec/PlistBuddy -c "Print :ProvisionedDevices" build/appstore/profile.plist >/dev/null 2>&1 && continue
      /usr/libexec/PlistBuddy -c "Print :ProvisionsAllDevices" build/appstore/profile.plist >/dev/null 2>&1 && continue
      PROFILE="$candidate"; APP_ID="$id"; break
    done
  fi
  [ -n "$PROFILE" ] && [[ "$APP_ID" == *".$BUNDLE_ID" ]] || { echo "No Mac App Store provisioning profile for $BUNDLE_ID (set APPSTORE_PROFILE)" >&2; exit 1; }
  security cms -D -i "$PROFILE" -o build/appstore/profile.plist
  TEAM_ID=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.team-identifier" build/appstore/profile.plist)
  rm -f build/appstore/profile.plist
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"

  ENTITLEMENTS=build/appstore/Voila.entitlements
  cp Resources/Voila-AppStore.entitlements "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $APP_ID" "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$ENTITLEMENTS"

  echo "▸ Signing with: $IDENTITY ($(basename "$PROFILE"))"
  xattr -cr "$APP"     # the store refuses quarantine and Finder attributes
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
  codesign --verify --strict --deep "$APP"

  PKG="dist/Voila-$VERSION-appstore.pkg"
  mkdir -p dist
  echo "▸ Packaging $PKG (signed with: $INSTALLER_IDENTITY)"
  # pkgbuild leaves out, without a word, a bundle whose name has a precomposed accent ("à" as
  # one character): it is packaged from a copy named with the decomposed form ("a" + accent),
  # the same name to the file system. The check after it catches an empty package.
  STAGE=build/appstore/pkg
  STAGED="$STAGE/$(printf 'Voila\xcc\x80.app')"
  rm -rf "$STAGE" "$PKG" && mkdir -p "$STAGE"
  ditto "$APP" "$STAGED"
  productbuild --component "$STAGED" /Applications --sign "$INSTALLER_IDENTITY" "$PKG" >/dev/null
  rm -rf "$STAGE"
  pkgutil --payload-files "$PKG" | grep -q "Contents/MacOS/Voila$" || { echo "✗ $PKG does not contain the app" >&2; exit 1; }
  pkgutil --check-signature "$PKG" | sed -n '1,4p'
  echo "✓ Done. Upload $PKG with Transporter, or: xcrun altool --upload-app -f \"$PKG\" -t macos"
  exit 0
fi

# Prefer a real signing identity (keeps Keychain access stable across rebuilds); fall back to ad-hoc.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application|Apple Development/ {print $2; exit}')}"
echo "▸ Signing with: ${IDENTITY:-ad-hoc}"
if [ $RELEASE = 1 ]; then
  [[ "$IDENTITY" == Developer\ ID\ Application* ]] || { echo "A Developer ID Application identity is required for --release" >&2; exit 1; }
  TIMESTAMP=(--timestamp)          # secure timestamp: required for notarization
else
  TIMESTAMP=(--timestamp=none)     # fast local builds
fi
SIGN=(codesign --force --options runtime "${TIMESTAMP[@]}" --sign "${IDENTITY:--}")
if [ $APPSTORE = 1 ]; then
  # The local sandboxed copy: same identity as a normal build, plus the sandbox entitlements.
  "${SIGN[@]}" --entitlements Resources/Voila-AppStore.entitlements "$APP"
  echo "✓ Done: $APP (sandboxed, for testing on this Mac)"
  exit 0
fi
# Sign inside-out: Sparkle's helpers, the framework, then the app.
FW="$APP/Contents/Frameworks/Sparkle.framework"
"${SIGN[@]}" "$FW/Versions/B/XPCServices/Installer.xpc"
"${SIGN[@]}" --preserve-metadata=entitlements "$FW/Versions/B/XPCServices/Downloader.xpc"
"${SIGN[@]}" "$FW/Versions/B/Autoupdate"
"${SIGN[@]}" "$FW/Versions/B/Updater.app"
"${SIGN[@]}" "$FW"
"${SIGN[@]}" "$APP"

if [ $INSTALL = 1 ]; then
  mkdir -p ~/Applications
  pkill -x Voila 2>/dev/null || true
  rm -rf ~/Applications/Voila.app ~/Applications/Voilà.app
  cp -R "$APP" ~/Applications/
  echo "▸ Installed to ~/Applications/Voilà.app"
  open ~/Applications/Voilà.app
fi
echo "✓ Done"
