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
- The effects fade with the scene's fog. The sky is only graded.
- Where the scene ends: the first flat draw after its models, by constant 89's w of the games' model shader. Models drawn after
  something flat, as in the pause menu, are left alone.
- The option "Shading" (Display, Picture): Original, Enhanced, Moody; the strengths are `kShadings` in `app/src/game_options.cpp`,
  stronger for Majora's Mask. Original is the default and leaves the picture as it was.
- Shadows of what the camera does not see are not possible this way: full shadow maps stay with `real-shadows.md`.

## Checks

- `tools/publish-build.sh <zip> <what> shading` publishes a build whose laptop test takes pictures with each choice at the same spot,
  by day and by night, on the title and paused, and times it off and on by turns.
- `scenes on` on the app's stdin logs the order of the draws, the lights and the projection of each new kind of picture.
