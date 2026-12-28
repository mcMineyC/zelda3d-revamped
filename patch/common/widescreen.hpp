// The app shows the top screen's 5:3 picture stretched to 16:9 (app/src/game_screens.cpp), so every
// 3D view is drawn as much wider: nothing in it is stretched, and more of the world shows at the sides.
#pragma once

namespace z3dmods {

inline constexpr float kWideStretch = (16.0F / 9.0F) / (5.0F / 3.0F);

} // namespace z3dmods
