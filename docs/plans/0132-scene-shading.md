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
- Effects light what is round them: a model drawn without depth that adds to the picture is a light at its place, in the colour the
  picture shows there, unless a lamp of the play state's list stands at it already.
- Metal is what the game lays a reflection map on (constant 92, a texture mapping of 3), when its texture stages read that map and the
  map is brighter in its middle than on its rim (`RasterizerVulkan::LooksLikeMetal`). OoT3D gives Link's clothes a map it never reads,
  and both games light the rims of cloth with a map that is dark in the middle. Those draws are made again into a depth
  image of their own; where it matches the scene's depth the pixel is metal (`Mirrored`). It is worn metal: normals evened over the flat
  faces and roughened by the texture, a blurred mirror of the scene added to the game's own look, or sky over ground where nothing is
  met, and wide highlights with a bright middle. Strong red, green and blue are paint, which mirrors little.
  Stone Tower's stone has the same kind of map for its gloss: a draw that stands where the world does is a part of the room and is no
  metal (`OfTheRooms`), or the floor mirrors Link's boots as a light patch and the pass takes 6 to 10 ms.
- Ice: the scene's collision polygons whose footstep material is ice (`SURFACE_MATERIAL_ICE`, both games) are drawn into an image of
  their distance, and where that is the picture's the pixel mirrors the scene and the sky, more the flatter it is looked over (`Frozen`).
  The polygons end at once where the games paint ice running out into snow, so the mirror comes up over 70 units from their rim,
  and where it meets nothing it is no darker than the ice.
  Mountain Village's ice is see-through and not in the depth buffer, so one pass (`vulkan_scene_surface.frag`) first
  writes the depth with the ice's own surface in it where that is nearer, and the others read that; without it the lake bed is shaded, in the bank's shadow.
  Ice of actors (blocks, platforms, frozen things) is not in the scene's collision.
- The option "Traced light": "On screen" follows light over the depth buffer, for the lamps' shadows and light thrown on by lit
  surfaces, evened out over the last pictures. "Path traced" follows it through the scene's triangles: transform feedback catches each
  recorded draw as its own vertex shader places it in view space, and an acceleration structure is built of them for each picture
  (`vk_scene_paths`). Rays then give the key light's and lamps' shadows, light thrown on over up to two surfaces, and what metal and water mirror.
- The option "Bounces per picture" is how many such ways are followed from each point (`SceneShading::bounces`); 0, Auto, leaves it
  to `vulkan_scene_lamps.frag`: 2 on screen, 1 path traced.
- The key light's rays pass through what is drawn only from its other side, as the shadow map does: a room's roof casts no shadow.
- Rays do not meet draws with an alpha test, whose textures cut holes in them. The shadow map still has those. What rays meet outside
  the picture has its corners' colours and no texture.
- Metal and water mirror lamps and glowing effects as soft spots (`Glows` in `vulkan_scene_compose.frag`), hidden behind what the mirrored
  way meets first. An effect has its colour from the picture, so one out of it is not mirrored.
- Night darkens what is outdoors, what is bright the most, before lamps light it (`SceneShading::NightOf`). A scene is outdoors when
  one of its lights stands where the time of day puts the sun, or across from it: angle `360 * time - 90` degrees in the world's XY
  plane, Z a sixth of Y. Rooms have lights that stand still. The time is `surroundings_time`: OoT3D's `skyboxTime`, MM3D's `time`.
- "Dynamically adjust quality" (`SceneShading::Adapt`): the graphics card's own times for the shading, read eight pictures later, and
  the time between pictures. Over 14 ms, or pictures that keep
  coming late for most of a second with the shading over 5 ms, lowers it a step. Late pictures in the three seconds after a place
  loads do not count, nor does a short burst: those are loading. It is raised after
  four seconds when the step's measured worth fits in 10.5 ms, else after 15, and twice as long each time that was too soon. The log
  tells each change as `[quality]`.
- The effects fade with the scene's fog. The sky is only graded.
- Where the scene ends: the first flat draw over it after its models, by constant 89's w of the games' model shader and a
  projection without perspective or no depth test. Flat draws in the scene (the sky's, effects) do not end it, nor do any
  before eight solid models. The One Screen menus draw in a part of the picture (480x320), whose models are no scene.
- The games draw the top screen at 480x400, its lines twice as fine.
- Where the scene is seen from: the inverse view (constants 76 to 78) in OoT3D; MM3D has texture coordinates there, so its rooms'
  model view (constants 4 to 6), the one nearest the play state's view.
- The option "Shading" (Display, Picture): Original, Enhanced, Moody; the strengths are `kShadings` in `app/src/game_options.cpp`,
  stronger for Majora's Mask. Original is the default and leaves the picture as it was.
- A model the game does not draw, being out of its view, casts no shadow. The games' blob shadows are still drawn (`real-shadows.md`).

## Checks

- `tools/publish-build.sh <zip> <what> shading [test-only]` publishes a build whose laptop test takes pictures with each choice at the same spot,
  by day and by night, on the title and paused, and times it off and on by turns.
- With `scenes on` the core's log also has `[times]`, what each part of the shading takes on the graphics card, and `[shine]`, how each
  material with a reflection map is textured.
- `scenes on` on the app's stdin logs the order of the draws, the lights and the projection of each new kind of picture.
