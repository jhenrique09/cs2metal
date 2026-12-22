# FEXCore's second table of blocks and its code buffers on the client, 22 December 2026

## Status

Measured on 22 December 2026 on the owner's Apple M1 Max, macOS 27.2, on a
display of 2560 by 1440 at 165 Hz, with the native arm64 host built from the
checkout at commit `ee9a904` and the changes of this commit, FEXCore at commit
`1c4f04b7` with the macOS port's patch and the patches of `native/fex/`, and
MoltenVK at commit `5189f8de` with the patches of `tools/moltenvk/` at level 8.
Every boot was offline, with `-insecure`, under the authorization in
`AGENTS.md`; the owner's video settings were put back afterwards. It answers
the two questions
[the client's measurement with its translations kept](TRANSLATION_CACHE_CLIENT_MEASUREMENT_2026-12-22.md)
left for a session with the screen. The owner allowed a patch of FEXCore's
code buffer that day. Not edited after the fact.

## Questions

1. A second table of blocks for each thread saves most of the entries to
   FEXCore's compiler. Does it give frames, and what memory does it take?
2. How much code does a session of the client write, and how many buffers
   does FEXCore start for it?
3. Is one buffer large enough for a session faster than upstream's four?
4. If not, which sizes are?

## Method

- **The still view.** As in the earlier measurements: `de_dust2`, bombsite A,
  no bots, a fixed place and direction, a window, every video setting at its
  lowest, 1280 by 720, `+fps_max 0`. Presents a second over thirty seconds,
  with the host's translations kept from an earlier boot unless a boot is
  said to fill them.
- **The match.** Five minutes with nine bots at the owner's settings, from an
  empty directory of translations, so that every block is compiled once. Two
  matches are not the same match: rounds end when they end. The counters and
  the errors are taken from them, not the frames.
- **The dedicated server.** A boot without a window, ten bots, 44 seconds, no
  translations kept.
- **The hosts.** Builds that differ in FEXCore's code buffers only: upstream's
  sizes, 16 MB doubling to 128 MB; one buffer of 512 MB from the start; 64 MB
  doubling to 512 MB; and the last with the threads that fill a buffer
  sharing the next, which is `native/fex/larger-code-buffers.patch`. Each
  counts the bytes of code written and the buffers started, and
  `CS2METAL_FEX_STATS` reports both. Each host has a directory of
  translations of its own.
- **The series.** Hosts alternate within a series, and a host is compared
  with another in the same series only.

## Results

### The second table

`FEX_DISABLEL2CACHE=0`, in the still view, two boots each way:

| | Without | With |
| --- | --- | --- |
| Presents a second | 200.5, 199.5 | 195.2, 196.9 |
| Blocks a thread's own table did not have, in 86 s | 1.39 M, 1.94 M | 0.32 M, 0.32 M |
| Time in the compiler's entry, all threads | 3.3 s, 3.9 s | 1.7 s, 1.6 s |
| The host's memory footprint | 6,652 MB, 6,653 MB | 7,057 MB, 7,023 MB |

- **The second table saves five entries in six and half the time in the
  compiler's entry, and the frames are 2% fewer.** (REFUTED as a gain) What
  it adds to every lookup that the first table answers was not looked for.
- **It takes 390 MB on the client.** (CONFIRMED)
- The frontend does not set the option.

### What a session writes

The match of five minutes, with upstream's sizes:

| When | Code written | Buffers started |
| --- | --- | --- |
| 4 s | 65.6 MB | 3 |
| 6 s | 121.5 MB | 4 |
| The map is reached, 20 s | 187.9 MB | 4 |
| The match starts | 216.5 MB | 4 |
| After five minutes of it | 232.8 MB | 4 |

- **The first three buffers, 112 MB, are full six seconds after the start,
  and the fourth, the largest upstream has, held 120.8 of its 128 MB after
  five minutes.** (CONFIRMED) A match writes 3.3 MB a minute, so the fourth was
  two minutes from full, and every later one fills in the time a match
  writes what 128 MB has room for beyond the code that still runs.
- 61,560 blocks were compiled and 74,253 more were taken from the file the
  same boot was writing: most of those are blocks a buffer dropped.
- **No buffer was seen to fill in a match.** What the frame costs when one
  does was not measured.

### One buffer of 512 MB

| | Upstream's sizes | One of 512 MB |
| --- | --- | --- |
| Dedicated server: code written | 80.9 MB in 3 buffers | 72.3 MB in 1 |
| Dedicated server: blocks compiled, time | 58,600, 2,785 ms | 50,300, 2,427 ms |
| Match: code written | 232.8 MB in 4 | 201.7 MB in 1 |
| Match: blocks compiled or loaded | 135,800 | 112,100 |
| Match: the map is reached | 20 s | 17 s |
| Still view, presents a second, same series | 201.7, 201.3 | 199.0, 199.3 |
| Still view: blocks loaded from the file, time of lookups | 128,900, 1.2 to 1.4 s | 105,500, 1.1 s |

- **One buffer translates a sixth less** and ran a match of five minutes
  with blocks linked across more than a direct branch reaches, with no
  error. (CONFIRMED)
- **The frames are not faster for it, and in the still view they are 1%
  fewer.** (CONFIRMED for the view, two boots each) In it the code that runs
  each frame lies among 189 MB of everything translated since the start;
  upstream's fourth buffer holds only what ran after the third filled. Which
  of the two costs, the links out of a direct branch's reach or the spread,
  was not separated.

### From 64 MB to 512 MB

A buffer that fills is still dropped, and each later one is larger. The still
view, in the order of the boots:

| Series | Host | Presents a second | Code written, buffers |
| --- | --- | --- | --- |
| 2 | 64 MB to 512 MB, filling | 202.4 | 252.1 MB, 7 |
| 2 | Upstream's sizes | 197.9 | 220.3 MB, 4 |
| 2 | 64 MB to 512 MB | 203.6 | 250.0 MB, 3 |
| 2 | Upstream's sizes | 198.6 | 220.7 MB, 4 |
| 3 | The patch, filling | 200.5 | 251.4 MB, 3 |
| 3 | Upstream's sizes | 196.0 | 220.3 MB, 4 |
| 3 | The patch | 202.5 | 250.6 MB, 3 |
| 3 | Upstream's sizes | 195.1 | 220.4 MB, 4 |
| 3 | The patch | 203.2 | 249.8 MB, 3 |

- **With these sizes the still view presents 202.4 to 203.6 times a second
  where upstream's sizes present 195.1 to 198.6 in the same series, 2 to 4%
  more.** (CONFIRMED, four boots against four) The view runs in the third
  buffer, of 256 MB, which holds the 58 MB written since the second filled.
- **Upstream's sizes gave fewer presents in each later series**, 201.7 in the
  first and 195.1 in the last, and the other hosts did not. Why was not
  found, so a host is compared within a series; the gain over the first
  series' 201.5 is 1%.
- On the way to the view this host loads 146,000 blocks from its file where
  upstream's sizes load 128,900, and its lookups take 1.5 s for 1.2 to 1.4:
  it drops 192 MB where upstream drops 112. The map is reached in 15 to 16 s
  by both.
- The dedicated server writes 79.3 MB in 2 buffers and compiles 56,400 blocks
  in 2,602 ms.
- **The match of five minutes with the patch**: 266.1 MB written in 3
  buffers, the second started between 4 and 6 s, the third as the map is
  reached, holding 74 MB at the end; no error of FEXCore's; the map reached in 18 s. The next buffer is
  started when 448 MB are written, which at a match's 3.3 MB a minute is
  about an hour on.

### Threads that fill a buffer together

- **The boot that filled the directory started 7 buffers for 252 MB.**
  (CONFIRMED) A thread that finds the buffer full asks for a larger one
  under the full buffer's lock, and the threads that found it full with it
  ask in turn, each starting one larger than the last: when the second
  buffer filled, five were started within two seconds, the sizes ran to
  512 MB, and each thread but the last lost what it had translated in
  between.
- With the first thread starting the buffer and the others taking it, the
  same boot starts 3. Its time in the compiler was the same, 8.0 s for 8.1:
  the buffers lost held little. What the change keeps is the order of the
  sizes, which the frames above depend on.

## What was not measured

- **A buffer filling in a match**, and the frames around it, with any host.
- **Why one buffer of 512 MB presents less**, and why upstream's sizes
  presented less from one series to the next.
- **Other maps, and a session that goes through the menu and a search**, where
  the buffers fill at other moments than on the way to this view.
- **A Mac other than the M1 Max.**

## What follows

1. `native/fex/larger-code-buffers.patch`, in this commit: buffers from 64 MB
   to 512 MB, one started by the threads that fill one together, and the two
   counters.
2. The second table stays off.
