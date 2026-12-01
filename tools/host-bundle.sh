#!/usr/bin/env bash
# Puts the host program into an application bundle, so that macOS sees the game
# as a game.
#
#   tools/host-bundle.sh <bundle.app> <host-program> [<version> [<identifier>]]
#
# A program outside a bundle has no Info.plist, and macOS takes what it knows
# of an application from that file. Game Mode, which gives a full-screen game
# the processor and the GPU ahead of background work, is offered only to an
# application that declares itself a game there (LSApplicationCategoryType, a
# games category, and LSSupportsGameMode). The keys are not inherited by a
# program an application starts, so it is the host itself, the process that
# owns the game's window, that has to live in a bundle that carries them.
#
# The bundle is <bundle.app>/Contents/MacOS/cs2, named as the game's own
# program is, with an Info.plist beside it. The Dock and the app switcher show
# the bundle's file name, so callers name it "Counter-Strike 2.app". The
# program is written beside its place and renamed, so that a running game keeps
# the program it started. An icon, if <bundle.app>/Contents/Resources/icon.icns is
# there already or is put there afterwards, is the bundle's.
#
# The identifier (default local.cs2metal.host) is also what Metal keys its
# shader cache by. A program outside a bundle shares one cache with every other
# such program, and any of them can empty it: the next start then compiles the
# game's shaders again, minutes of black screen. The native arm64 host gets a
# bundle and an identifier of its own (local.cs2metal.native) for that reason.
#
# The microphone line is what macOS shows when the game first asks for the
# microphone, for voice chat; an application without one is refused it.
#
# When Fossilize is built (CS2METAL_FOSSILIZE_DIR, by default where
# tools/fossilize-build.sh puts it), the bundle also gets what the shader cache
# needs (docs/SHADER_CACHE_DECISION.md): the replayer and the merger beside the
# host, because Metal files a replay's work under the identifier of the bundle
# the replayer runs from, and the capture layer, with its manifest in
# Contents/Resources/vulkan/explicit_layer.d, for CS2METAL_PIPELINE_LAYER.
set -euo pipefail

app="${1:?usage: host-bundle.sh <bundle.app> <host-program> [<version> [<identifier>]]}"
program="${2:?usage: host-bundle.sh <bundle.app> <host-program> [<version> [<identifier>]]}"
version="${3:-0}"
identifier="${4:-local.cs2metal.host}"

[ -f "$program" ] || {
    echo "host-bundle: no host program at $program" >&2
    exit 1
}
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$program" "$app/Contents/MacOS/cs2.new"
chmod 755 "$app/Contents/MacOS/cs2.new"
mv "$app/Contents/MacOS/cs2.new" "$app/Contents/MacOS/cs2"
# Before 1 December 2026 the program was MacOS/cs2metal.
rm -f "$app/Contents/MacOS/cs2metal"

cat > "$app/Contents/Info.plist.new" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Counter-Strike 2</string>
    <key>CFBundleDisplayName</key><string>Counter-Strike 2</string>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>cs2</string>
    <key>CFBundleIconFile</key><string>icon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.action-games</string>
    <key>LSSupportsGameMode</key><true/>
    <key>GCSupportsGameMode</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Counter-Strike 2 uses the microphone for voice chat.</string>
</dict>
</plist>
PLIST
mv "$app/Contents/Info.plist.new" "$app/Contents/Info.plist"

fossilize="${CS2METAL_FOSSILIZE_DIR:-$HOME/cs2-metal/src/fossilize-pinned/lib}"
if [ -f "$fossilize/libVkLayer_fossilize.dylib" ]; then
    for tool in fossilize-replay fossilize-merge-db; do
        cp "$fossilize/$tool" "$app/Contents/MacOS/$tool.new"
        chmod 755 "$app/Contents/MacOS/$tool.new"
        mv "$app/Contents/MacOS/$tool.new" "$app/Contents/MacOS/$tool"
    done
    mkdir -p "$app/Contents/Frameworks" "$app/Contents/Resources/vulkan/explicit_layer.d"
    cp "$fossilize/libVkLayer_fossilize.dylib" "$app/Contents/Frameworks/libVkLayer_fossilize.dylib.new"
    mv "$app/Contents/Frameworks/libVkLayer_fossilize.dylib.new" "$app/Contents/Frameworks/libVkLayer_fossilize.dylib"
    sed -e 's|"library_path": *"[^"]*"|"library_path": "../../../Frameworks/libVkLayer_fossilize.dylib"|' \
        "$fossilize/VkLayer_fossilize.json" > "$app/Contents/Resources/vulkan/explicit_layer.d/VkLayer_fossilize.json"
    [ -f "$fossilize/LICENSE" ] && cp "$fossilize/LICENSE" "$app/Contents/Resources/vulkan/Fossilize-LICENSE.txt"
elif [ -n "${CS2METAL_FOSSILIZE_DIR:-}" ]; then
    echo "host-bundle: no Fossilize in $fossilize (tools/fossilize-build.sh)" >&2
    exit 1
fi
# Makes Launch Services read the bundle again.
touch "$app"
