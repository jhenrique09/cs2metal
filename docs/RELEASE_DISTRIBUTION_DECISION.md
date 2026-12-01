# Decision: built releases of the app are distributed

## Status

Accepted on 28 November 2026 by the project owner, who asked for a
standalone disk image distributed as a GitHub release, with an app that sets
up the game, updates itself from those releases, and starts the game
([the app](STANDALONE_APP.md)). It changes the distribution section of the
[policy](ANTI_CHEAT_AND_INTEGRITY_POLICY.md), and closes two rows of
[future work](FUTURE_WORK.md): the signed, self-contained bundle and the
guest's C library as a release download. Asked again the same day, the
owner confirmed in so many words that the app may carry and distribute
glibc, SDL, and MoltenVK.

## Context

Until this decision everything was built on the player's Mac from a checkout:
the hosts with rustup, the guest's C library in Docker, the shims with clang,
and SDL and MoltenVK came from the Vulkan SDK the player installed. That asks
the player for four developer tools and about an hour. A release that carries
the built pieces asks for none.

## Decision

1. CI builds `CS2 Metal.app` and publishes it, as a disk image and as the zip
   the app's updater installs, with their SHA-256 checksums, as a GitHub
   release of the repository (`.github/workflows/release.yml`).
2. The app carries what the project builds (the two hosts and the launcher)
   and these third-party pieces, each with its licence in the app's
   `Resources/licenses` and its source named in `launcher/THIRD_PARTY.md`:
   - the guest's C library, glibc 2.31 with cs2metal's patch (LGPL-2.1 or
     later): its source is Debian's package and the patch is in the repository;
   - FEXCore with AArchX's macOS port (MIT and LGPL-2.1 or later), linked into
     the native host, which is therefore offered under the GPL-3.0 with its
     whole source;
   - SDL 3 (zlib), the Vulkan loader, MoltenVK, and vulkaninfo (Apache-2.0),
     unchanged from the LunarG Vulkan SDK. (Since 30 November 2026 MoltenVK is
     built from a pinned commit of its source instead:
     [decision](MOLTENVK_BUILD_DECISION.md).)
3. Nothing of Valve's is in a release, and the repository still tracks no
   binary. The game, steamcmd, and the Steam Linux Runtime's libraries are
   downloaded by the app on the player's Mac, from Valve's servers, with an
   anonymous steamcmd sign-in; the shims are generated there from the
   player's files. (Since 29 November 2026 the app carries the game's icon:
   [decision](GAME_ICON_DECISION.md).)
4. The app updates itself only to a release of the repository it was built
   from, whose archive matches its published checksum and carries the same
   identifier and the release's version; if the app is signed by a developer
   team, the new one must be signed by the same team.
5. Releases are signed ad hoc until the owner has a Developer ID; the
   workflow signs and notarizes when the secrets are set.

## Consequences

- The project becomes a distributor of LGPL and Apache-licensed binaries, with
  the duty to keep their notices and offer their source; the release workflow
  builds from the tagged commit, so the source of every release is that commit.
- An ad hoc signed app needs one approval in System Settings, Privacy &
  Security, on each Mac; macOS may also warn when it is moved. A Developer ID
  removes that.
- The scripts of [getting started](GETTING_STARTED.md) stay the way to build
  from a checkout, and share `~/cs2-metal` with the app.
- What the rules of the policy say about the game, Valve Anti-Cheat, and
  Steam is unchanged; the app starts online by default as `run.sh` does
  ([decision](ONLINE_DEFAULT_DECISION.md)) and says what that risks before the
  first online start.
