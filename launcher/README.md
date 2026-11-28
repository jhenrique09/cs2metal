# CS2 Metal app

The standalone app: setup, updates of the game and of itself, and the game's
start. What it does and why is in
[docs/STANDALONE_APP.md](../docs/STANDALONE_APP.md).

```
Sources/CS2MetalKit/   everything but the windows: steamcmd, Steam, the runtime,
                       the host's commands, the launch plan, releases, strings
Sources/CS2Metal/      the SwiftUI app: AppModel (the flows) and the screens
Sources/make-artwork/  draws the icon and the disk image's background at build time
Resources/             the string tables, en and pt-BR
packaging/             entitlements and the release notes template
Tests/                 Swift Testing, run by tools/check.sh and CI
```

Build and try it:

```bash
cd launcher && swift test                 # the library's tests
cd .. && tools/package-app.sh             # dist/CS2 Metal.app, the .dmg, the .zip
"dist/CS2 Metal.app/Contents/MacOS/CS2Metal" --snapshot /tmp/screens   # every screen, both languages
```

The app runs only from inside a packaged bundle, which carries the hosts and
libraries it starts. `CS2METAL_HOME=<dir>` points it at another data tree;
`--anywhere` lets it run outside Applications; `--no-play` skips the
automatic start.

Strings: add a key to `Resources/en.lproj/Localizable.strings` and to every
other language with the same format specifiers; the tests check both.
