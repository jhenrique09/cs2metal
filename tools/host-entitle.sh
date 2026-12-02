#!/usr/bin/env bash
# Signs a host bundle (tools/host-bundle.sh) with the cross-architecture
# entitlement, so that the processor keeps x86's memory order for the guest
# (docs/HARDWARE_TSO_MEASUREMENT_2026-12-02.md).
#
#   tools/host-entitle.sh <bundle.app> <profile.provisionprofile> <identity>
#
# com.apple.developer.cross-architecture-support is restricted: macOS grants it
# only to the main executable of a bundle whose embedded provisioning profile
# allows it. The profile comes from a paid Apple developer team, from an App ID
# with the "Cross-architecture Compatibility Framework" capability: a
# development profile names the Macs it runs on, a Developer ID one runs on
# any. <identity> is the certificate the profile names (Apple Development, or
# Developer ID Application), as codesign takes it.
#
# The bundle takes the profile's App ID as its identifier, which Metal keys
# the shader cache by: the first start after the change compiles the game's
# shaders again. The host keeps every entitlement of
# launcher/packaging/host.entitlements, under the hardened runtime that a
# certificate's signature turns on. What the bundle carries beside the host
# (Fossilize's replayer and merger, libraries) is signed first, with the same
# identity. Nothing of the game's is touched.
set -euo pipefail

usage="usage: host-entitle.sh <bundle.app> <profile.provisionprofile> <identity>"
app="${1:?$usage}"
profile="${2:?$usage}"
identity="${3:?$usage}"
root="$(cd "$(dirname "$0")/.." && pwd)"
fail() {
    echo "host-entitle: $*" >&2
    exit 1
}

[ -x "$app/Contents/MacOS/cs2" ] || fail "no host in $app (tools/host-bundle.sh makes it)"
[ -f "$app/Contents/Info.plist" ] || fail "no Info.plist in $app"
[ -f "$profile" ] || fail "no provisioning profile at $profile"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
security cms -D -i "$profile" > "$work/profile.plist" 2> /dev/null ||
    fail "$profile is not a signed provisioning profile"
value() { plutil -extract "$1" raw -o - "$work/profile.plist" 2> /dev/null; }

[ "$(value Entitlements.com\\.apple\\.developer\\.cross-architecture-support)" = true ] ||
    fail "the profile does not allow com.apple.developer.cross-architecture-support: add the capability to its App ID and make the profile again"
app_id="$(value Entitlements.com\\.apple\\.application-identifier)" ||
    fail "the profile names no application identifier"
team="$(value Entitlements.com\\.apple\\.developer\\.team-identifier)" ||
    fail "the profile names no team"
case "$app_id" in
    "$team".*) identifier="${app_id#"$team".}" ;;
    *) fail "the profile's application identifier $app_id is not its team's ($team)" ;;
esac
case "$identifier" in
    *'*'*) fail "the profile's App ID $identifier is a wildcard: the capability needs an explicit one" ;;
esac
expires="$(value ExpirationDate)" || expires=""

# The host's entitlements, and the three that tie it to the profile.
cp "$root/launcher/packaging/host.entitlements" "$work/host.entitlements"
plutil -insert com\\.apple\\.application-identifier -string "$app_id" "$work/host.entitlements"
plutil -insert com\\.apple\\.developer\\.team-identifier -string "$team" "$work/host.entitlements"
plutil -insert com\\.apple\\.developer\\.cross-architecture-support -bool YES "$work/host.entitlements"

plutil -replace CFBundleIdentifier -string "$identifier" "$app/Contents/Info.plist"
cp "$profile" "$app/Contents/embedded.provisionprofile"

sign() { codesign --force --sign "$identity" --timestamp=none --options runtime "$@"; }
for nested in "$app"/Contents/Frameworks/*.dylib "$app"/Contents/MacOS/*; do
    [ -f "$nested" ] || continue
    [ "$(basename "$nested")" = cs2 ] && continue
    sign --entitlements "$root/launcher/packaging/host.entitlements" "$nested"
done
sign --entitlements "$work/host.entitlements" "$app"
codesign --verify --strict "$app" || fail "the signature does not verify"
codesign -d --entitlements - --xml "$app" 2> /dev/null | grep -q cross-architecture-support ||
    fail "the signed host does not carry the entitlement"
echo "host-entitle: $app is $identifier, entitled for hardware TSO${expires:+ until $expires}"
