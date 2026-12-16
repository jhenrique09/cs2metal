# Decision: give a texture ShaderWrite only when it is first bound as storage

## Status

Accepted on 1 December 2026, as item 1 of the ideas from Recall the owner asked
to test, under the owner's instruction to implement each idea that shows a
measured effect. It adds a patch to the pinned MoltenVK
([build decision](MOLTENVK_BUILD_DECISION.md), point 6).

Narrowed on 15 December 2026 to colour attachments of one level, after it made
weapon finishes flash black
([measurement](SKIN_FLICKER_MEASUREMENT_2026-12-15.md)).

## Context

- **Apple's GPUs compress render targets without loss, and ShaderWrite turns
  that off** for colour formats. (CONFIRMED,
  [measurement](LOSSLESS_COMPRESSION_MEASUREMENT_2026-12-01.md))
- **MoltenVK gives every image with the storage usage ShaderWrite.** The game
  gives that usage to ten full-screen and half-screen targets and binds one of
  them as a storage image. (CONFIRMED, same measurement)
- **Without ShaderWrite on the others a frame takes 7% less GPU time** at the
  fixed view, outside the scatter of alternating boots. (CONFIRMED, same)
- **Recall answered the same case in DXMT** by making such textures without
  the usage and moving a texture to a writable copy at its first real use.
- **A Metal texture's usage cannot change**, and with Metal 3 argument buffers
  MoltenVK writes a texture's resource identifier into a descriptor when the
  descriptor is written.

## Decision

1. `tools/moltenvk/shader-write-on-first-storage-use.patch` makes an image
   with the storage usage without ShaderWrite when it is also a colour
   attachment and has one level, one sample, optimal tiling, one plane, no
   aliasing and no atomics, and a texture of its own rather than one placed in a
   heap. Only render targets gain from the compression. Until 15 December 2026
   the first two conditions were missing, and the textures the game paints
   weapon finishes into, once and through storage, were deferred too.
2. A descriptor write that binds such an image as a storage image first waits
   for the device to be idle, copies the texture into one with ShaderWrite, and
   puts that in its place; image views follow the new texture, as they already
   follow a swapchain's.
3. The old texture and its views stay alive and resident until the image is
   destroyed: a descriptor written before the change still names them.
4. `MVK_CONFIG_DEFER_SHADER_WRITE=0` turns it off.

## Consequences

- A frame at the measured view takes 7% less GPU time, and the game presents
  about 7% more frames where the GPU limits it.
- The first storage binding of each such image stops the game until the GPU
  is idle and the copy is done: three times a session, as the map loads.
- A descriptor the game wrote before that binding reads the texture as it was
  at the copy, until the game writes it again. This was expected to last a
  frame or so; it lasts as long as the game uses the descriptor set, which for a
  weapon's finish was as long as the weapon was drawn. (CONFIRMED,
  [measurement](SKIN_FLICKER_MEASUREMENT_2026-12-15.md)) It still holds for the
  three targets deferred and then bound as the map loads, where no fault was
  seen.
- Each image so moved keeps a second texture for its life: three in a
  session, about 8 MB.
- Writing to a storage image through a descriptor the game wrote before the
  change would write to the old texture. The game binds an image as storage
  through that same write, so it does not happen here; another program could
  meet it, and `MVK_CONFIG_DEFER_SHADER_WRITE=0` is the way back.
