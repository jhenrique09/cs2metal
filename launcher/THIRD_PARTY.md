# Third-party software in CS2 Metal.app

CS2 Metal is free software under the GNU General Public License, version 3
(`licenses/cs2metal-GPL-3.0.txt`). Its source is at the repository the app
updates from (shown in Settings, About). The app carries these components,
unchanged unless said otherwise:

| Component | Where in the app | Licence | Source |
| --- | --- | --- | --- |
| GNU C Library 2.31 (Debian 2.31-13+deb11u14), with cs2metal's patch | `Resources/guest/` | LGPL-2.1-or-later | Debian's `glibc` source package; the patch and build are in `guest/glibc/` of the repository |
| FEXCore (FEX-Emu), with the macOS port of AArchX | linked into `Helpers/Counter-Strike 2.app` | MIT (FEX), LGPL-2.1-or-later (the port) | github.com/FEX-Emu/FEX and github.com/mont127/AArchX, at the revisions pinned in `tools/fex-build.sh` |
| SDL 3 | `Frameworks/SDL3.framework` | zlib | github.com/libsdl-org/SDL, as shipped in the LunarG Vulkan SDK |
| Vulkan loader | `Frameworks/libvulkan.1.dylib` | Apache-2.0 | github.com/KhronosGroup/Vulkan-Loader, as shipped in the LunarG Vulkan SDK |
| MoltenVK, with the libraries it links (SPIRV-Cross, SPIRV-Tools, cereal) | `Frameworks/libMoltenVK.dylib` | Apache-2.0 (cereal: BSD-3-Clause) | github.com/KhronosGroup/MoltenVK at the commit pinned in `tools/moltenvk-build.sh`, which builds it with the patches in `tools/moltenvk/`; its dependencies at the revisions that commit names |
| Fossilize: the capture layer, `fossilize-replay`, `fossilize-merge-db`, with the libraries they link (miniz, rapidjson, volk) | `Helpers/Counter-Strike 2.app/Contents/Frameworks/libVkLayer_fossilize.dylib`, `Helpers/Counter-Strike 2.app/Contents/MacOS/` | MIT (miniz, rapidjson, volk: MIT) | github.com/ValveSoftware/Fossilize at the commit pinned in `tools/fossilize-build.sh`, which builds it with the patches in `tools/fossilize/` |
| vulkaninfo | `Helpers/vulkaninfo` | Apache-2.0 | github.com/KhronosGroup/Vulkan-Tools, as shipped in the LunarG Vulkan SDK |

Because the native host links LGPL code statically, the whole program is
offered under the GPL-3.0, which the LGPL permits, with its complete source
in the repository and the build in `tools/fex-build.sh` and
`tools/package-app.sh`.

Of Valve's, the app carries only the game's icon (`launcher/artwork/game-icon.png`,
[decision](../docs/GAME_ICON_DECISION.md)). Counter-Strike 2, steamcmd, and the Steam
Linux Runtime are downloaded from Valve's servers on the player's Mac, and the
game talks to the player's own Steam for macOS. Counter-Strike and Steam are
trademarks of Valve Corporation; CS2 Metal is not affiliated with or endorsed
by Valve.
