#!/bin/bash
# baseline-guard:allow new build script, no prior baseline exists
# Build a fully standalone MyHome.app: the Swift binary plus the MLX / Swift
# back-deployment libraries it needs. The backend is the native Swift one
# (NativeBackend); no Python runtime, bridge script or tinytuya is bundled
# (removed 2026-12-08). The result runs from any location (or another Mac).
#
# Config (devices.json) is NOT bundled; the app reads it from the data
# directory named in Info.plist (MYHOME_DATA_DIR, default Application Support/MyHome).
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_ROOT="$(cd "$APP_DIR/.." && pwd)"
# Output goes to a staging dir by default and is never installed anywhere:
# copy the bundle to /Applications yourself. Override with MYHOME_OUT_DIR.
OUT_DIR="${MYHOME_OUT_DIR:-$APP_DIR/build/standalone}"
BUNDLE="$OUT_DIR/MyHome.app"
ZIP="$OUT_DIR/MyHome-standalone.zip"
ENTITLEMENTS="$APP_DIR/Xcode/MyHome.entitlements"
INFO_PLIST="$APP_DIR/Xcode/Info.plist"
# Signing identity: "-" is ad-hoc, which is a new app to the keychain on every build, so macOS asks
# for the login password again. Set MYHOME_SIGN_IDENTITY for a given cert, or a team (MYHOME_SIGN_TEAM,
# else this clone's `git config myhome.signteam`, which is never pushed) for the valid Apple Development
# certificate of that team, found by its own team field.
SIGN_IDENTITY="${MYHOME_SIGN_IDENTITY:--}"
MYHOME_SIGN_TEAM="${MYHOME_SIGN_TEAM:-$(git -C "$REPO_ROOT" config --get myhome.signteam || true)}"
if [ "$SIGN_IDENTITY" = "-" ] && [ -n "$MYHOME_SIGN_TEAM" ]; then
    while read -r hash; do
        subject="$(security find-certificate -a -Z -p | awk -v h="$hash" '/^SHA-1 hash:/ {on = ($3 == h)} on && !/^SHA/' | openssl x509 -noout -subject 2>/dev/null || true)"
        if printf '%s' "$subject" | grep -Eq "OU ?= ?${MYHOME_SIGN_TEAM}([,/]|$)"; then SIGN_IDENTITY="$hash"; break; fi
    done < <(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')
    if [ "$SIGN_IDENTITY" = "-" ]; then
        echo "build-standalone: no valid Apple Development certificate for team $MYHOME_SIGN_TEAM" >&2
        exit 1
    fi
fi
BUNDLE_ID="${MYHOME_BUNDLE_ID:-com.myhome.app}"
APP_VERSION="${MYHOME_VERSION:-1.0}"
APP_BUILD="${MYHOME_BUILD:-1}"
# The minimum macOS, from the Xcode project's own deployment target (one source of truth).
MIN_MACOS="$(sed -n 's/.*MACOSX_DEPLOYMENT_TARGET = \([0-9.]*\);.*/\1/p' "$APP_DIR/MyHome.xcodeproj/project.pbxproj" | sort -u)"
if [ -z "$MIN_MACOS" ] || [ "$(printf '%s\n' "$MIN_MACOS" | wc -l)" -ne 1 ]; then
    echo "build-standalone: MACOSX_DEPLOYMENT_TARGET missing or inconsistent in the Xcode project: '$MIN_MACOS'" >&2
    exit 1
fi

# Ship guard: a bundle that will replace /Applications/MyHome.app must be built
# from committed code that equals the release branch on origin. Building from
# an uncommitted worktree, or one behind origin, silently dropped fixes before.
# A `ship` release build (SHIP_COMMIT = HEAD, not a preview) may be ahead of
# origin: it contains every origin commit, and ship pushes it right after the
# build passes and before it installs, so nothing is dropped or hidden.
# MYHOME_ALLOW_UNSHIPPED=1 allows a throwaway test build (stamped as such).
RELEASE_REMOTE="${MYHOME_RELEASE_REMOTE:-origin}"
RELEASE_BRANCH="${MYHOME_RELEASE_BRANCH:-master}"
GIT_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"
GIT_DIRTY="$(git -C "$REPO_ROOT" status --porcelain --untracked-files=normal)"
echo "==> ship guard ($RELEASE_REMOTE/$RELEASE_BRANCH)"
git -C "$REPO_ROOT" fetch -q "$RELEASE_REMOTE" "$RELEASE_BRANCH" \
  || { echo "ship guard: cannot fetch $RELEASE_REMOTE/$RELEASE_BRANCH" >&2; exit 1; }
RELEASE_COMMIT="$(git -C "$REPO_ROOT" rev-parse "$RELEASE_REMOTE/$RELEASE_BRANCH")"
GUARD_ERRORS=""
[ -n "$GIT_DIRTY" ] && GUARD_ERRORS="${GUARD_ERRORS}  - uncommitted changes:
$(echo "$GIT_DIRTY" | sed 's/^/      /')
"
SHIP_RELEASE_AHEAD=0
if [ "${SHIP_COMMIT:-}" = "$GIT_COMMIT" ] && [ -z "${SHIP_PREVIEW:-}" ] \
   && git -C "$REPO_ROOT" merge-base --is-ancestor "$RELEASE_COMMIT" "$GIT_COMMIT"; then
  SHIP_RELEASE_AHEAD=1
fi
[ "$GIT_COMMIT" != "$RELEASE_COMMIT" ] && [ "$SHIP_RELEASE_AHEAD" = "0" ] && GUARD_ERRORS="${GUARD_ERRORS}  - HEAD ${GIT_COMMIT:0:7} != $RELEASE_REMOTE/$RELEASE_BRANCH ${RELEASE_COMMIT:0:7} (commit, merge, push first)
"
SHIP_STATE="release"
if [ -n "$GUARD_ERRORS" ]; then
  if [ "${MYHOME_ALLOW_UNSHIPPED:-0}" = "1" ]; then
    SHIP_STATE="unshipped-test-build"
    echo "ship guard: OVERRIDDEN (MYHOME_ALLOW_UNSHIPPED=1) - do not install this build:" >&2
    printf '%s' "$GUARD_ERRORS" >&2
  else
    echo "ship guard: refusing to build a bundle that would drop or hide fixes:" >&2
    printf '%s' "$GUARD_ERRORS" >&2
    echo "Set MYHOME_ALLOW_UNSHIPPED=1 only for a throwaway test build." >&2
    exit 1
  fi
fi

echo "==> swift build (release)"
swift build -c release --package-path "$APP_DIR"
BIN_DIR="$(swift build -c release --package-path "$APP_DIR" --show-bin-path)"

echo "==> assemble $BUNDLE"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/MyHome.app/Contents/MacOS" \
         "$STAGE/MyHome.app/Contents/Resources"
cp "$BIN_DIR/MyHomeApp" "$STAGE/MyHome.app/Contents/MacOS/MyHome"
# MLX links the Swift back-deployment runtime lib libswiftCompatibilitySpan; it is
# in /usr/lib/swift only on new macOS, so ship it next to the binary (@loader_path
# is on the binary's rpath) to keep the app running on the macOS 14 floor.
SWIFT_COMPAT_LIB="$(dirname "$(xcrun --find swiftc)")/../lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib"
[ -f "$SWIFT_COMPAT_LIB" ] || SWIFT_COMPAT_LIB="$(dirname "$(xcrun --find swiftc)")/../lib/swift/macosx/libswiftCompatibilitySpan.dylib"
[ -f "$SWIFT_COMPAT_LIB" ] || { echo "missing libswiftCompatibilitySpan.dylib" >&2; exit 1; }
cp "$SWIFT_COMPAT_LIB" "$STAGE/MyHome.app/Contents/MacOS/"
# MLX loads its compiled Metal kernels from this SwiftPM resource bundle; without
# it the MLX speech backend aborts at first use.
MLX_BUNDLE="$BIN_DIR/mlx-swift_Cmlx.bundle"
[ -d "$MLX_BUNDLE" ] || { echo "missing $MLX_BUNDLE (MLX backend would abort)" >&2; exit 1; }
cp -R "$MLX_BUNDLE" "$STAGE/MyHome.app/Contents/Resources/mlx-swift_Cmlx.bundle"
# Every other SwiftPM resource bundle the app links (e.g. MyHomeApp_HomeReach.bundle, the shared
# reach wording): Bundle.module traps at first use when its bundle is missing from Resources.
for RES_BUNDLE in "$BIN_DIR"/MyHomeApp_*.bundle; do
  [ -d "$RES_BUNDLE" ] || continue
  case "$RES_BUNDLE" in *Tests.bundle) continue ;; esac
  cp -R "$RES_BUNDLE" "$STAGE/MyHome.app/Contents/Resources/"
done
[ -d "$STAGE/MyHome.app/Contents/Resources/MyHomeApp_HomeReach.bundle" ] || { echo "missing MyHomeApp_HomeReach.bundle (app would trap at first reach text)" >&2; exit 1; }
cp "$APP_DIR/AppIcon.icns" "$STAGE/MyHome.app/Contents/Resources/AppIcon.icns"
# Warm/cool white endpoints for a lit Briturn card (GlowLook); the iPhone reads them from asset colour sets.
cp "$APP_DIR/MacTheme.plist" "$STAGE/MyHome.app/Contents/Resources/MacTheme.plist"
# Apple's wallpapers for Settings > Wallpaper, when they have been made on this Mac
# (scripts/make-apple-wallpapers.swift; gitignored). Without them the app does not offer them.
WALLPAPERS="$APP_DIR/Config/AppleWallpapersMac"
if [ -d "$WALLPAPERS" ]; then
  WALLPAPERS_NAME="$(/usr/libexec/PlistBuddy -c 'Print :Glow:wallpaper:appleFolder' "$APP_DIR/MacTheme.plist")"
  cp -R "$WALLPAPERS" "$STAGE/MyHome.app/Contents/Resources/$WALLPAPERS_NAME"
  echo "==> Apple's wallpapers bundled ($(du -sh "$WALLPAPERS" | cut -f1))"
else
  echo "==> no $WALLPAPERS: this build does not offer Apple's wallpapers"
fi

# Single source of truth: Xcode/Info.plist, with its build-setting variables
# resolved here (the Xcode project resolves the same ones).
sed -e 's/\$(DEVELOPMENT_LANGUAGE)/en/' \
    -e 's/\$(EXECUTABLE_NAME)/MyHome/' \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/" \
    -e 's/\$(PRODUCT_NAME)/MyHome/' \
    -e 's/\$(PRODUCT_BUNDLE_PACKAGE_TYPE)/APPL/' \
    -e "s/\$(MARKETING_VERSION)/$APP_VERSION/" \
    -e "s/\$(CURRENT_PROJECT_VERSION)/$APP_BUILD/" \
    -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/$MIN_MACOS/" \
    "$INFO_PLIST" > "$STAGE/MyHome.app/Contents/Info.plist"
# CFBundleIconFile is not in the Xcode plist (asset catalog there); add it.
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" \
    "$STAGE/MyHome.app/Contents/Info.plist"
# Provenance: which commit this bundle is, so an installed app can be checked
# (defaults read /Applications/MyHome.app/Contents/Info MyHomeGitCommit).
/usr/libexec/PlistBuddy -c "Add :MyHomeGitCommit string $GIT_COMMIT" \
    -c "Add :MyHomeShipState string $SHIP_STATE" \
    "$STAGE/MyHome.app/Contents/Info.plist"
plutil -lint "$STAGE/MyHome.app/Contents/Info.plist"
if grep -q '\$(' "$STAGE/MyHome.app/Contents/Info.plist"; then
  echo "unresolved variable in Info.plist" >&2; exit 1
fi

# Sign the nested back-deployment dylib first, then the app with hardened
# runtime + entitlements.
echo "==> codesign (identity: $SIGN_IDENTITY, hardened runtime)"
codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp=none \
  "$STAGE/MyHome.app/Contents/MacOS/libswiftCompatibilitySpan.dylib"
codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp=none \
  --entitlements "$ENTITLEMENTS" "$STAGE/MyHome.app"
codesign --verify --deep --strict "$STAGE/MyHome.app"

# Every non-system dylib the main binary links must be inside the bundle.
echo "==> otool -L check"
while IFS= read -r lib; do
  case "$lib" in
    /usr/lib/*|/System/*) ;;
    @rpath/*|@executable_path/*|@loader_path/*)
      name="${lib#*/}"
      if ! find "$STAGE/MyHome.app/Contents" -path "*/$name" | grep -q .; then
        echo "unresolved bundled library: $lib" >&2; exit 1
      fi ;;
    *) echo "unexpected external library: $lib" >&2; exit 1 ;;
  esac
done < <(otool -L "$STAGE/MyHome.app/Contents/MacOS/MyHome" | tail -n +2 | awk '{print $1}')

mkdir -p "$OUT_DIR"
rm -rf "$BUNDLE"
mv "$STAGE/MyHome.app" "$BUNDLE"
echo "==> done: $BUNDLE"
du -sh "$BUNDLE"

# Distributable zip: ditto (not zip) preserves the signature and Finder
# metadata; without --sequesterRsrc symlinks/ACLs and the code-signing layout
# would be mangled.
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$BUNDLE" "$ZIP"
echo "==> zip: $ZIP"
du -h "$ZIP"
