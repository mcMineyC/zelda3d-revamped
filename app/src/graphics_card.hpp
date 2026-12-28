// Which graphics card the core renders on.
#pragma once

namespace z3d::app {

// Points the core at a discrete card where the system lists another kind first, as a laptop with
// two may. Before each game loads, with SDL's video up. Without an answer the core keeps the first.
void chooseGraphicsCard();

} // namespace z3d::app
