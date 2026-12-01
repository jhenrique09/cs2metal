# GPU time a frame at a fixed view, 1 December 2026

## Status

Measured on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with the
native arm64 host and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/` (invariant positions, new render targets cleared to zero),
the owner's video settings (a full screen window, 1920 by 1080, two-sample
multisampling, FSR on at `videocfg_fsr_detail` 2) unless a row says
otherwise. Every boot was offline, with `-insecure`, under the authorization
in `AGENTS.md`; the owner's settings file was put back after each. It answers
the owner's question of the same day, whether changes to the driver could
raise the frame rate. Not edited after the fact.

## Questions

1. Does the GPU limit the frame at this view?
2. Do the costs MoltenVK adds to a render area smaller than its targets, which
   FSR makes of every scene pass, take GPU time?
3. Do the driver's patch for invariant positions, and the anti-aliasing mode,
   cost GPU time?

## Method

- **A view that does not move.** `de_mirage`, the counter-terrorists' side,
  the player put at one position and angle (`setpos`, `setang`, cheats on in
  that offline session), time nearly stopped (`host_timescale 0.001`), HUD on.
- **GPU time.** A diagnostic build of the same driver summed the time each
  Metal command buffer spent on the GPU and reported it every two seconds per
  present, with the presents a second. Fifteen reports, 30 s, per boot. The
  build is not kept.
- **Variants.** Driver experiments switched on by an environment variable in
  that build; game options on the command line or in the settings file. One
  boot each, the baseline three times.

## Results

| Boot | What differs | Presents a second | GPU a present |
| --- | --- | --- | --- |
| A | nothing | 141.8 | 7.07 ms |
| A, again | nothing | 142.9 | 7.01 ms |
| A, a third time | nothing | 141.8 | 7.05 ms |
| B | `+r_vulkan_accurate_renderarea 0` | 133.3 | 7.52 ms |
| C | CMAA2 in place of two-sample multisampling | 159.9 | 6.24 ms |
| D | render areas at the origin taken as whole targets: native load and store actions, no clear drawn | 142.2 | 7.04 ms |
| E | a partial multisample resolve done in one pass, not expanded, copied, and resolved whole | 143.6 | 6.97 ms |
| F | the driver without the invariant-position patch | 120.0 | 7.61 ms |

- **The GPU limits the frame here**: busy 100% in every report, and the
  presents a second are the inverse of the GPU time. (CONFIRMED)
- **The measure repeats within 1%**: 7.01 to 7.07 ms over three boots of the
  baseline. (CONFIRMED)
- **MoltenVK's handling of partial render areas costs nothing measurable.**
  Neither native load and store actions (D) nor a one-pass partial resolve (E)
  moved the GPU time out of the baseline's range. (CONFIRMED for this view)
- **The render area option makes it slower**: 7% more GPU time. (CONFIRMED)
- **Invariant positions cost nothing measurable.** The driver without them was
  slower, in one boot that also had its pipelines converted again (the patch
  changes the pipeline cache's identity). (not shown either way beyond that)
- **CMAA2 in place of multisampling: 11% less GPU time, 13% more presents.**
  (CONFIRMED for this view)

## Interpretation

- The GPU time is the game's own rendering. The two driver costs that reading
  MoltenVK's source pointed to are not where it goes, so neither experiment
  became a patch.
- The anti-aliasing mode is the setting that moves the frame rate at this
  view; it is the owner's choice of picture.

## Open

- GPU time by pass, from Metal's counters, would say which of the game's
  passes take it. Not measured.
- A match, with players moving, may load the processor rather than the GPU.
