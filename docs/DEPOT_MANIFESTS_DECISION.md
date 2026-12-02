# Decision: the app keeps a copy of the installed build's depot manifests

## Status

Accepted on 2 December 2026 by the project owner, after issue #7.

## Context

steamcmd keeps the manifest of every depot it installs, the list of that depot's
files, in Steam's `depotcache` folder: on macOS the folder of Steam for macOS,
`~/Library/Application Support/Steam/depotcache`. An update compares the installed
build's manifests with the new build's. When the installed ones are gone from
`depotcache`, steamcmd asks Steam for them again, and Steam grants the anonymous
account the request code of the public build's manifests only. The update then
stops with `Failed to get manifest request code, 'Access Denied'` in the content
log, which steamcmd reports as "No connection" and state `0x6`, and a repair
(`app_update 730 validate`) stops the same way. In issue #7 a player's
`depotcache` had lost the manifests of build 26879581, so build 27045800 could
never be installed. Nothing of cs2metal deletes that folder; the cause there is
not known (cleaning Steam's download cache and cleaning apps are candidates).

The [Steam bridge design](STEAM_BRIDGE_DESIGN.md) says cs2metal does not modify any
Steam file.

## Decision

The app keeps its own copy of the installed build's manifests in
`<home>/data/depot-manifests/`, and puts back into `depotcache` those that are
missing before steamcmd runs. This is a second bounded exception to "does not
modify any Steam file":

- The names come from `InstalledDepots` in steamcmd's app manifest
  (`<game>/steamapps/appmanifest_730.acf`); only names made of digits are used.
- After a download, update, or repair that ended well, and whenever the app finds
  an installed game, the manifests are copied from `depotcache` to the store, and
  the store's manifests of builds no longer installed are removed once the
  current build's are all there.
- Before steamcmd runs, a manifest of the installed build that `depotcache` lacks
  is copied back from the store. A file `depotcache` holds is never replaced, and
  nothing else in Steam's folder is written.
- The copies are the files steamcmd downloaded for this installation, kept on
  this Mac; they are never tracked or published.

## Consequences

- An update no longer depends on `depotcache` keeping old manifests. The copy is
  about 3.5 MB.
- A game whose manifests were lost before the app kept a copy is not saved by
  this: the app cannot get those manifests back.
- `--diagnose` reports, for the installed manifests, how many `depotcache` and the
  store hold.
- The scripts (`tools/common.sh`) do not keep the copy.
