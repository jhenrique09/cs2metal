#!/usr/bin/env bash
# Installs the LunarG Vulkan SDK for macOS without its window, for CI: the
# app carries its SDL3.framework, Vulkan loader, and vulkaninfo. Its MoltenVK
# is not carried: tools/moltenvk-build.sh builds the driver.
#
#   tools/install-vulkan-sdk.sh [version] [dir]
#
# The default version is the one the app was built and tested with; the SDK
# goes to <dir>/<version> (default ~/VulkanSDK), where tools/common.sh finds it.
set -euo pipefail

version="${1:-1.4.363.1}"
dir="${2:-$HOME/VulkanSDK}"
target="$dir/$version"
if [ -f "$target/macOS/lib/libMoltenVK.dylib" ]; then
    echo "install-vulkan-sdk: $version is already in $target"
    exit 0
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 5 -o "$work/sdk.zip" "https://sdk.lunarg.com/sdk/download/$version/mac/vulkansdk-macos-$version.zip"
ditto -x -k "$work/sdk.zip" "$work/unpacked"
installer="$(find "$work/unpacked" -maxdepth 4 -path '*.app/Contents/MacOS/*' -type f | head -1)"
[ -n "$installer" ] || {
    echo "install-vulkan-sdk: no installer in the archive" >&2
    exit 1
}
# Not the "usr" component, which copies into /usr/local and needs an
# administrator: the app takes what it carries from the SDK's own tree.
"$installer" --root "$target" --accept-licenses --default-answer --confirm-command install \
    com.lunarg.vulkan.core com.lunarg.vulkan.sdl2
for file in macOS/lib/libMoltenVK.dylib macOS/lib/libvulkan.1.dylib macOS/bin/vulkaninfo \
    macOS/lib/SDL3.xcframework/macos-arm64_x86_64/SDL3.framework/SDL3; do
    [ -e "$target/$file" ] || {
        echo "install-vulkan-sdk: the SDK lacks $file" >&2
        exit 1
    }
done
echo "install-vulkan-sdk: $version installed in $target"
