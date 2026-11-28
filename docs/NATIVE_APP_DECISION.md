# Decision: the app runs the game on the native host only

## Status

Accepted on 28 November 2026 by the project owner: "the default engine must
be the native one, without Rosetta, without an option to switch". It applies
to [the app](STANDALONE_APP.md). The scripts of a checkout keep both hosts:
`run.sh` starts the Rosetta 2 host, and `run.sh -native` the native one.

## Context

The [native route](NATIVE_ROUTE_DECISION.md) said the native host would
become the default once an alternating series of boots showed it at least as
fast as the Rosetta host. The [second measurement](NATIVE_SECOND_MEASUREMENT_2026-11-28.md)
found the two level within scatter. Apple has said Rosetta becomes a reduced
tool after macOS 27 ([horizon](ROSETTA_HORIZON_DECISION.md)). Until now the
native host was experimental, and `run.sh -native` always started it offline
and without the Steam overlay.

## Decision

1. The app carries one host, the native one, and no Rosetta 2 host; there is
   no setting to choose. The app does not check for or install Rosetta.
2. The native host in the app starts online unless offline is chosen, like the
   Rosetta host before it: online is the default by the owner's
   [decision](ONLINE_DEFAULT_DECISION.md), and the app says what it risks
   before the first online start. The owner already plays online on the
   native host.
3. The Steam overlay is inserted into the native host, as it was into the
   Rosetta host: its renderer is a universal library. The owner turned it on
   the same day and will try it; a setting turns it off.

## Consequences

- A release is smaller (the disk image went from 16 to 11 MB) and Macs without
  Rosetta can play.
- Automated contributors still start the game only with `-insecure`; whether
  the native host behaves online as the Rosetta host did is for the owner to
  see.
- Whether the Steam overlay works in the native host is for the owner to see
  (`run.sh -native` still leaves it out).
