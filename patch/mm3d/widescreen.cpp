// Widescreen: the function that builds a View's projections (0x18D528)
// keep the aspect of the view's rectangle in it; it is kept wider here (docs/plans/0114-picture-as-wide-as-the-screen.md).
#include "../common/widescreen.hpp"
#include "options.hpp"

namespace z3dmods::mm3d {

// From hooks.s, for the aspect as the game computed it.
float viewAspect(float aspect) {
  return options().widescreen != 0 ? aspect * kWideStretch : aspect;
}

} // namespace z3dmods::mm3d
