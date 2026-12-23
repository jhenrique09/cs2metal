#!/usr/bin/env bash
# Builds CS2 Metal.app, the standalone app that sets the game up, keeps it and
# itself up to date, and starts it, and packs it into a disk image for a
# GitHub release (.github/workflows/release.yml runs this).
#
#   tools/package-app.sh [--snapshots <dir>] [--skip-build]
#
# Output, in dist/:
#   CS2 Metal.app
#   CS2Metal-<version>.dmg      what people download
#   CS2Metal-<version>.zip      what the app's updater downloads (ditto archive)
#   SHA256SUMS
#
# What goes in the app:
#   - the launcher (launcher/, Swift), arm64;
#   - the native host (aarch64-apple-darwin, FEXCore linked in; tools/fex-build.sh
#     must have run), in a bundle of its own (tools/host-bundle.sh). The app
#     needs no Rosetta: the host, steamcmd, and Steam are all arm64;
#   - the guest's C library, checked against guest/glibc/SHA256SUMS;
#   - from the Vulkan SDK, thinned to arm64: SDL3.framework, the Vulkan loader,
#     and vulkaninfo;
#   - MoltenVK at the commit tools/moltenvk-build.sh pins, which must have run,
#     thinned to arm64 (docs/MOLTENVK_BUILD_DECISION.md);
#   - Fossilize's capture layer, replayer, and merger at the commit
#     tools/fossilize-build.sh pins, which must have run, thinned to arm64, in
#     the host's bundle (docs/SHADER_CACHE_DECISION.md);
#   - tools/low-preset.sh, the string tables, and the licences.
# Nothing of Valve's is in it: the game, steamcmd, and the Steam runtime are
# downloaded by the app on the player's Mac.
#
# Environment:
#   VERSION                    the version (default: the newest v* tag, else 0.0.0-dev)
#   CS2METAL_REPOSITORY        owner/name whose releases update the app (default:
#                              GITHUB_REPOSITORY, else the origin remote)
#   CS2METAL_SIGN_IDENTITY     a "Developer ID Application" identity; without it the
#                              app is signed ad hoc and macOS asks people to allow it
#                              in System Settings the first time
#   CS2METAL_NOTARY_PROFILE    a notarytool keychain profile: notarize and staple
#   CS2METAL_HOST_PROFILE      a provisioning profile allowing
#                              com.apple.developer.cross-architecture-support: the
#                              host is signed with it (tools/host-entitle.sh) and the
#                              processor keeps x86's memory order for the game. Needs
#                              CS2METAL_SIGN_IDENTITY, or CS2METAL_HOST_SIGN_IDENTITY
#                              when the profile names another certificate. The host
#                              takes the profile's App ID as its identifier
#   VULKAN_SDK, CS2METAL_GLIBC_FROM: as in build.sh
#   CS2METAL_MOLTENVK_DIR      where tools/moltenvk-build.sh built the driver
#                              (default ~/cs2-metal/src/moltenvk-pinned)
#   CS2METAL_FOSSILIZE_DIR     where tools/fossilize-build.sh put Fossilize
#                              (default ~/cs2-metal/src/fossilize-pinned/lib)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/common.sh"
cd "$root"

snapshots=""
skip_build=0
while [ $# -gt 0 ]; do
    case "$1" in
        --snapshots) snapshots="${2:?--snapshots needs a directory}"; shift ;;
        --skip-build) skip_build=1 ;;
        *) fail "unknown option $1 (see the top of tools/package-app.sh)" ;;
    esac
    shift
done

version="${VERSION:-}"
if [ -z "$version" ]; then
    version="$(git describe --tags --match 'v[0-9]*' --abbrev=0 2> /dev/null || echo v0.0.0-dev)"
fi
version="${version#v}"
build_number="$(git rev-list --count HEAD 2> /dev/null || echo 1)"
commit="$(git rev-parse --short HEAD 2> /dev/null || echo unknown)"
repository="${CS2METAL_REPOSITORY:-${GITHUB_REPOSITORY:-}}"
if [ -z "$repository" ]; then
    repository="$(git remote get-url origin 2> /dev/null | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')"
fi
case "$repository" in */*) ;; *) repository="" ;; esac

sdk="$(vulkan_sdk)"
[ -n "$sdk" ] && [ -f "$sdk/lib/libvulkan.1.dylib" ] || fail "no Vulkan SDK (set VULKAN_SDK or install it in ~/VulkanSDK)"
# Not the SDK's MoltenVK, whose release draws the game without the colour of
# its textures.
moltenvk="$moltenvk_dir/lib"
[ -f "$moltenvk/libMoltenVK.dylib" ] || fail "MoltenVK is not built: run tools/moltenvk-build.sh, then this again"
# A driver built before tools/moltenvk/ last changed would be packed as it is.
driver_is_pinned "$root/tools/moltenvk-build.sh" ||
    fail "MoltenVK in $moltenvk is not the build tools/moltenvk-build.sh pins: run it, then this again"
fossilize="${CS2METAL_FOSSILIZE_DIR:-$fossilize_dir/lib}"
[ -f "$fossilize/libVkLayer_fossilize.dylib" ] && [ -x "$fossilize/fossilize-replay" ] ||
    fail "Fossilize is not built: run tools/fossilize-build.sh, then this again"
sdl="$sdk/lib/SDL3.xcframework/macos-arm64_x86_64/SDL3.framework"
[ -d "$sdl" ] || fail "the Vulkan SDK has no universal SDL3.framework at $sdl"

glibc="target/guest-glibc"
matches() { (cd "$1" 2> /dev/null && shasum -a 256 -c --quiet "$root/guest/glibc/SHA256SUMS" > /dev/null 2>&1); }
if ! matches "$glibc"; then
    [ -n "${CS2METAL_GLIBC_FROM:-}" ] && matches "$CS2METAL_GLIBC_FROM" ||
        fail "the guest's C library is not built (tools/guest-glibc.sh) or does not match guest/glibc/SHA256SUMS"
    glibc="$CS2METAL_GLIBC_FROM"
fi

if [ "$skip_build" = 0 ]; then
    say "building the host"
    cargo build --release -p cs2metal --locked
    say "building the launcher"
    (cd launcher && swift build -c release --arch arm64 --product CS2Metal && swift build -c release --arch arm64 --product make-artwork)
fi
host_bin="target/release/cs2metal"
[ -x "$host_bin" ] || fail "no host at $host_bin"
# The arm64 build runs guest code only with FEXCore linked in.
[ "$(nm "$host_bin" 2> /dev/null | grep -c FEXCore)" -gt 0 ] ||
    fail "the host was built without FEXCore: run tools/fex-build.sh, then this again"
bin_path="$(cd launcher && swift build -c release --arch arm64 --show-bin-path)"
launcher_bin="$bin_path/CS2Metal"
artwork_bin="$bin_path/make-artwork"
[ -x "$launcher_bin" ] || fail "the launcher is not built"

dist="$root/dist"
app="$dist/CS2 Metal.app"
contents="$app/Contents"
rm -rf "$app" "$dist/artwork"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Frameworks" "$contents/Resources/guest" \
    "$contents/Resources/vulkan/icd.d" "$contents/Resources/scripts" "$contents/Resources/licenses" "$dist/artwork"

say "drawing the artwork"
"$artwork_bin" "$dist/artwork" launcher/artwork/game-icon.png > /dev/null

say "assembling $app ($version, $commit)"
cp "$launcher_bin" "$contents/MacOS/CS2Metal"
cp "$dist/artwork/AppIcon.icns" "$contents/Resources/AppIcon.icns"
cp launcher/artwork/game-icon.png "$contents/Resources/game-icon.png"
cp -R launcher/Resources/en.lproj launcher/Resources/pt-BR.lproj "$contents/Resources/"
for library in ld-linux-x86-64.so.2 libc.so.6 libdl.so.2 libm.so.6 libpthread.so.0 librt.so.1; do
    cp "$glibc/$library" "$contents/Resources/guest/"
done
install -m 755 tools/low-preset.sh "$contents/Resources/scripts/low-preset.sh"

# The native host's identifier, which Metal keys its shader cache by.
# With Fossilize: the replay must run from the host's bundle to fill its cache.
CS2METAL_FOSSILIZE_DIR="$fossilize" \
    tools/host-bundle.sh "$contents/Helpers/Counter-Strike 2.app" "$host_bin" "$version" local.cs2metal.native
cp "$dist/artwork/AppIcon.icns" "$contents/Helpers/Counter-Strike 2.app/Contents/Resources/icon.icns"

ditto "$sdl" "$contents/Frameworks/SDL3.framework"
rm -rf "$contents/Frameworks/SDL3.framework/Headers" "$contents/Frameworks/SDL3.framework/Versions/Current/Headers" \
    "$contents/Frameworks/SDL3.framework/Resources/CMake" "$contents/Frameworks/SDL3.framework/Versions/Current/Resources/CMake"
cp "$sdk/lib/libvulkan.1.dylib" "$moltenvk/libMoltenVK.dylib" "$contents/Frameworks/"
driver_manifest_for ../../../Frameworks/libMoltenVK.dylib > "$contents/Resources/vulkan/icd.d/MoltenVK_icd.json"
cp "$sdk/bin/vulkaninfo" "$contents/Helpers/vulkaninfo"
install_name_tool -add_rpath @executable_path/../Frameworks "$contents/Helpers/vulkaninfo" 2> /dev/null || true
# Only the arm64 slices: nothing in the app runs under Rosetta.
for binary in "$contents/Frameworks/libvulkan.1.dylib" "$contents/Frameworks/libMoltenVK.dylib" \
    "$contents/Frameworks/SDL3.framework/Versions/A/SDL3" "$contents/Helpers/vulkaninfo" \
    "$contents/Helpers/Counter-Strike 2.app/Contents/MacOS/"fossilize-* \
    "$contents/Helpers/Counter-Strike 2.app/Contents/Frameworks/libVkLayer_fossilize.dylib"; do
    case "$(lipo -archs "$binary")" in
        *x86_64*) lipo -thin arm64 "$binary" -output "$binary.thin" && mv "$binary.thin" "$binary" ;;
    esac
done

cp LICENSE "$contents/Resources/licenses/cs2metal-GPL-3.0.txt"
cp launcher/THIRD_PARTY.md "$contents/Resources/licenses/THIRD_PARTY.md"
cp "$sdl/Resources/LICENSE.txt" "$contents/Resources/licenses/SDL3-zlib.txt"
[ -f "$sdk/../Licenses/LICENSE.txt" ] && cp "$sdk/../Licenses/LICENSE.txt" "$contents/Resources/licenses/VulkanSDK.txt"
[ -f "$moltenvk/LICENSE" ] && cp "$moltenvk/LICENSE" "$contents/Resources/licenses/MoltenVK-Apache-2.0.txt"
[ -f "$fossilize/LICENSE" ] && cp "$fossilize/LICENSE" "$contents/Resources/licenses/Fossilize-MIT.txt"
fex_license="${CS2METAL_FEX_DIR:-$HOME/cs2-metal/src/fex-native}/FEX/LICENSE"
[ -f "$fex_license" ] && cp "$fex_license" "$contents/Resources/licenses/FEX-MIT.txt"

cat > "$contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>CS2 Metal</string>
    <key>CFBundleDisplayName</key><string>CS2 Metal</string>
    <key>CFBundleIdentifier</key><string>local.cs2metal.launcher</string>
    <key>CFBundleExecutable</key><string>CS2Metal</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build_number</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>pt-BR</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>LSArchitecturePriority</key><array><string>arm64</string></array>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>CS2 Metal asks Steam to quit before it adds the game to Steam's library.</string>
    <key>NSHumanReadableCopyright</key><string>Free software under the GPL-3.0. Not affiliated with Valve.</string>
    <key>CS2MetalCommit</key><string>$commit</string>
    <key>CS2MetalRepository</key><string>$repository</string>
</dict>
</plist>
PLIST

# Signs from the inside out: libraries, helpers, the hosts, then the app.
identity="${CS2METAL_SIGN_IDENTITY:--}"
sign() {
    local entitlements="$1"
    shift
    if [ "$identity" = "-" ]; then
        codesign --force --sign - --timestamp=none "$@"
    else
        codesign --force --sign "$identity" --timestamp --options runtime ${entitlements:+--entitlements "$entitlements"} "$@"
    fi
}
say "signing ($([ "$identity" = "-" ] && echo "ad hoc" || echo "$identity"))"
sign "" "$contents/Frameworks/libvulkan.1.dylib" "$contents/Frameworks/libMoltenVK.dylib"
sign "" "$contents/Frameworks/SDL3.framework"
sign launcher/packaging/host.entitlements "$contents/Helpers/vulkaninfo"
for host in "$contents"/Helpers/*.app; do
    # What the host's bundle carries beside the host is signed before it.
    for nested in "$host"/Contents/Frameworks/*.dylib; do
        [ -f "$nested" ] && sign "" "$nested"
    done
    for nested in "$host"/Contents/MacOS/*; do
        [ "$(basename "$nested")" = cs2 ] || sign launcher/packaging/host.entitlements "$nested"
    done
    if [ -n "${CS2METAL_HOST_PROFILE:-}" ]; then
        host_identity="${CS2METAL_HOST_SIGN_IDENTITY:-$identity}"
        [ "$host_identity" != "-" ] || fail "CS2METAL_HOST_PROFILE needs a signing identity (CS2METAL_SIGN_IDENTITY)"
        tools/host-entitle.sh "$host" "$CS2METAL_HOST_PROFILE" "$host_identity"
    else
        sign launcher/packaging/host.entitlements "$host"
    fi
done
sign launcher/packaging/launcher.entitlements "$app"
codesign --verify --deep --strict "$app"

if [ -n "$snapshots" ]; then
    say "rendering the screens to $snapshots"
    "$contents/MacOS/CS2Metal" --snapshot "$snapshots"
fi

notarize() {
    [ -n "${CS2METAL_NOTARY_PROFILE:-}" ] && [ "$identity" != "-" ] || return 0
    say "notarizing $(basename "$1")"
    xcrun notarytool submit "$1" --keychain-profile "$CS2METAL_NOTARY_PROFILE" --wait
}

zip="$dist/CS2Metal-$version.zip"
dmg="$dist/CS2Metal-$version.dmg"
rm -f "$zip" "$dmg"
if [ -n "${CS2METAL_NOTARY_PROFILE:-}" ] && [ "$identity" != "-" ]; then
    ditto -c -k --keepParent "$app" "$zip"
    notarize "$zip"
    xcrun stapler staple "$app"
fi
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"

say "making the disk image"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/CS2 Metal.app"
ln -s /Applications "$stage/Applications"
mkdir "$stage/.background"
quietly tiffutil -cathidpicheck "$dist/artwork/dmg-background.png" "$dist/artwork/dmg-background@2x.png" \
    -out "$stage/.background/background.tiff"
rw="$stage.rw.dmg"
quietly hdiutil create -volname "CS2 Metal" -srcfolder "$stage" -fs HFS+ -format UDRW -ov "$rw"
mount="$(mktemp -d)"
quietly hdiutil attach -nobrowse -noverify -mountpoint "$mount" "$rw"
# The window's layout is Finder's to write; where Finder cannot be asked (a
# session without a desktop), the disk image works without it.
osascript > /dev/null 2>&1 << APPLESCRIPT || say "Finder did not lay out the window; the disk image works without it"
tell application "Finder"
    set theDisk to disk (POSIX file "$mount" as alias)
    open theDisk
    set w to container window of theDisk
    set current view of w to icon view
    set toolbar visible of w to false
    set statusbar visible of w to false
    set bounds of w to {200, 120, 840, 520}
    set o to icon view options of w
    set arrangement of o to not arranged
    set icon size of o to 112
    set text size of o to 13
    set background picture of o to file ".background:background.tiff" of theDisk
    set position of item "CS2 Metal.app" of theDisk to {160, 190}
    set position of item "Applications" of theDisk to {480, 190}
    update theDisk without registering applications
    delay 1
    close w
end tell
APPLESCRIPT
chflags hidden "$mount/.background" 2> /dev/null || true
sync
quietly hdiutil detach "$mount" || quietly hdiutil detach -force "$mount"
quietly hdiutil convert "$rw" -format ULMO -o "$dmg"
rm -f "$rw"
if [ "$identity" != "-" ]; then
    codesign --force --sign "$identity" --timestamp "$dmg"
    notarize "$dmg" && [ -n "${CS2METAL_NOTARY_PROFILE:-}" ] && xcrun stapler staple "$dmg"
fi

(cd "$dist" && shasum -a 256 "$(basename "$dmg")" "$(basename "$zip")" > SHA256SUMS)
say "done: $(du -sh "$dmg" | cut -f1) disk image, $(du -sh "$app" | cut -f1) app"
say "  $dmg"
say "  $zip"
