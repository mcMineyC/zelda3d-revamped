---
id: 0132
title: Expressive shading of the 3D scenes
status: in-progress
created: 2026-12-28
---

# Expressive shading of the 3D scenes

Asked for 2026-12-28: better, more realistic shading in both games, above all in Majora's Mask, more expressive and moody, and
switched by a setting.

## Design

- One pass in the core (`renderer_vulkan/vk_scene_shading`) over the finished 3D scene, before the HUD is drawn on it. No shader of
  the games' own is changed, so nothing new has to be compiled while playing.
- From the depth buffer: ambient occlusion at two sizes, short shadows towards the scene's key light, and how each surface faces that
  light. Then a glow of what is bright and a grade: contrast, saturation, cool shadows and warm lights, a darker rim.
- The key light is the directional light that is brightest on most of the scene, read from the draws (vertex light constants, or the
  PICA's fragment lights in Majora's Mask), so shadows turn with the time of day. A light level with the ground casts none.
- Shadow maps: the scene's own draws are made again from the key light, with their own pipelines and other projection constants, so
  no new shader is compiled and leaves keep their holes. The map covers 1320 by 2200 units ahead of the eye.
- Water reflects the scene (screen space) with ripples and a glint, where the collision's water boxes say it lies. Boxes of other
  rooms, or hidden ones, are left out.
- The key light shows in the air where the shadow map lets it through (shafts), and mist lies low in the colour of the scene's fog.
- The point lights of the play state's list (torches, lamps, fairies) light the surfaces near them and have a halo.
- Water and lights are read by `app/src/surroundings_host`, by the offsets under `surroundings_` in each game's `interpolation.toml`.
- The effects fade with the scene's fog. The sky is only graded.
- Where the scene ends: the first flat draw after its models, by constant 89's w of the games' model shader. Models drawn after
  something flat, as in the pause menu, are left alone.
- The option "Shading" (Display, Picture): Original, Enhanced, Moody; the strengths are `kShadings` in `app/src/game_options.cpp`,
  stronger for Majora's Mask. Original is the default and leaves the picture as it was.
- A model the game does not draw, being out of its view, casts no shadow. The games' blob shadows are still drawn (`real-shadows.md`).

## Checks

- `tools/publish-build.sh <zip> <what> shading` publishes a build whose laptop test takes pictures with each choice at the same spot,
  by day and by night, on the title and paused, and times it off and on by turns.
- `scenes on` on the app's stdin logs the order of the draws, the lights and the projection of each new kind of picture.
