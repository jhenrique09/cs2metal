# Decision: the app carries the game's icon

## Status

Accepted on 29 November 2026 by the project owner, who asked for Counter-Strike
2's own icon on the app, in the Dock, on the disk image, and in the README, as
a file in the repository rather than one made on each Mac from the player's
installation. It makes one exception to the rule of `AGENTS.md`
and `CONTRIBUTING.md` that no game file is tracked.

## Context

The app first drew an icon of its own, then made a Dock tile at run time from
the installation's `game/csgo/resource/game-icon.bmp`, so that nothing of
Valve's was tracked or carried. The owner wants the game's icon everywhere the
app appears, including Finder and the disk image, which no run-time copy can
reach, and accepted that the icon is Valve's artwork: Valve may ask for it to be
removed.

## Decision

1. `launcher/artwork/game-icon.png` is the game's 512-pixel icon, converted to
   PNG from the installation's `game-icon.bmp`. It is the only game file the
   repository tracks.
2. `make-artwork` draws it on the rounded square of a macOS icon for the app
   and the host, and the app carries the PNG for its own windows
   ([the app](STANDALONE_APP.md), Look). The README's banner shows it.
3. The app keeps saying, in its window and its About, that it is not
   affiliated with or endorsed by Valve, and that Counter-Strike and Steam are
   Valve's trademarks.

## Consequences

- If Valve asks, the icon goes, and the app returns to an icon of its own.
- No other game file is tracked: the rule stands for everything else.
