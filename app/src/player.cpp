#include "player.hpp"

#include "emulator.hpp"
#include "game_options.hpp"
#include "game_window.hpp"
#include "keyboard_applet.hpp"
#include "local_time.hpp"
#include "mod_swap.hpp"
#include "pad_input.hpp"
#include "slot_link.hpp"
#include "frame_interpolation.hpp"

#include "common/settings.h"

#include <lucent/log.h>
#include <lucent/text.h>

#include <algorithm>
#include <ctime>
#include <system_error>
#include <vector>

namespace z3d::app {

namespace {

// Less than half a second: a flicker shows between presents beside each other.
constexpr unsigned kMarkFrames = 24;
constexpr size_t kMarksKept = 10;

} // namespace

Player::Left Player::run() {
  // The key that left the picker or a screen over the game would otherwise press something.
  do {
    (void)window_.pollMenu([](const SDL_Event &) {
    });
  } while (pad_.gameInputHeld() && !window_.closeRequested());
  (void)window_.takeMenuRequest();
  (void)window_.takeReportRequest();
  (void)window_.takeMarkRequest();
  (void)window_.takeSettingsRequest();
  (void)link_.takeOptionsRequest();
  const bool interpolate = options_.frameInterpolation();
  const bool interpolating = interpolation_.setMode(interpolate ? FrameInterpolation::Mode::On
                                                                : FrameInterpolation::Mode::Off);
  lucent::info("z3d", "frame interpolation {}", interpolating && interpolate ? "on" : "off");
  (void)emulator_.takePacing();
  auto report = std::chrono::steady_clock::now() + kPacingReport;
  // The core paces itself (frame limit) and reads the pad through the window's event pump.
  Left left = Left::Closed;
  while (!window_.closeRequested()) {
    if (window_.takeMenuRequest()) {
      left = Left::Menu;
      break;
    }
    // Escape goes back out of a pause screen, as B does; in play it opens the options.
    bool settings = window_.takeSettingsRequest();
    if (settings && window_.settingsByKey() && link_.screenUp()) {
      pad_.pressBack();
      settings = false;
    }
    if (settings || link_.takeOptionsRequest()) {
      left = Left::Settings;
      break;
    }
    if (keyboard_.waiting()) {
      left = Left::Keyboard;
      break;
    }
    if (window_.takeReportRequest()) {
      // The frame the player is looking at, both screens, for the report.
      emulator_.runFrames(1, Emulator::Capture::Screens);
      left = Left::Report;
      break;
    }
    if (window_.takeMarkRequest()) {
      mark();
    }
    emulator_.runFrames(1, recorder_ || markFrames_ != 0 ? Emulator::Capture::Top
                                                         : Emulator::Capture::None);
    if (recorder_) {
      recorder_->add(emulator_.frame());
    }
    if (markFrames_ != 0) {
      --markFrames_;
      marked_->add(emulator_.frame());
    }
    swapMods();
    if (std::chrono::steady_clock::now() >= report) {
      lucent::info("z3d", "pacing {}", emulator_.takePacing().text());
      lucent::info("z3d", "interpolation {}", interpolation_.takeOutcomes());
      report += kPacingReport;
    }
  }
  interpolation_.setMode(FrameInterpolation::Mode::Off);
  return left;
}

void Player::mark() {
  namespace fs = std::filesystem;
  ++Settings::values.scene_marks;
  std::error_code failed;
  const fs::path folder = marks_ / localTime(std::time(nullptr), "%Y%m%d-%H%M%S");
  fs::create_directories(folder, failed);
  if (failed) {
    lucent::warn("flicker", "no folder for the pictures: {}", failed.message());
    return;
  }
  std::vector<fs::path> kept;
  for (const fs::directory_entry &each : fs::directory_iterator(marks_, failed)) {
    if (each.is_directory(failed)) {
      kept.push_back(each.path());
    }
  }
  // Their names are their times.
  std::ranges::sort(kept);
  for (size_t i = 0; i + kMarksKept < kept.size(); ++i) {
    fs::remove_all(kept[i], failed);
  }
  marked_.emplace(folder);
  markFrames_ = kMarkFrames;
  lucent::info("flicker", "marked by the player: {} pictures in {}", kMarkFrames,
               lucent::text::utf8(folder));
}

void Player::swapMods() {
  const std::optional<ModKey> key = window_.takeModKey();
  if (!key) {
    return;
  }
  if (*key == ModKey::ToggleTextures) {
    mods_.setTextures(!mods_.texturesOn());
    return;
  }
  // A failed swap leaves the game as it was, options included.
  if (mods_.setPatch(*key == ModKey::ReloadPatch || !mods_.patchOn())) {
    options_.apply(emulator_, pad_);
  }
}

} // namespace z3d::app
