// Widescreen: the two functions that build a View's projections (FUN_00478dec, View_Apply's, and FUN_00463cf8)
// keep the aspect of the view's rectangle in it; it is kept wider here (docs/plans/0114-picture-as-wide-as-the-screen.md).
#include "../common/widescreen.hpp"
#include "options.hpp"

namespace z3dmods::oot3d {

// From hooks.s, for the aspect as the game computed it.
float viewAspect(float aspect) {
  return options().widescreen != 0 ? aspect * kWideStretch : aspect;
}

} // namespace z3dmods::oot3d
