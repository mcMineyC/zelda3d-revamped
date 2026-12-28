// The pace of play for the log: each slow frame as it happens, and every few seconds the frames'
// times. A pause (a menu, a boot) is no frame.
#pragma once

#include <lucent/log.h>

#include <algorithm>
#include <chrono>
#include <cstddef>
#include <vector>

namespace z3d::app {

class FramePace {
public:
  void frame() {
    const Clock::time_point now = Clock::now();
    if (last_ != Clock::time_point{}) {
      const std::chrono::duration<double, std::milli> took = now - last_;
      times_.push_back(took.count());
      if (took.count() > kSlow) {
        lucent::info("pace", "slow frame: {:.0f} ms", took.count());
      }
      if (times_.size() >= kFrames) {
        report();
      }
    }
    last_ = now;
  }
  void pause() {
    last_ = {};
  }

private:
  using Clock = std::chrono::steady_clock;
  static constexpr double kSlow = 33.4;
  static constexpr size_t kFrames = 300;

  void report() {
    std::ranges::sort(times_);
    const auto slow = times_.end() - std::ranges::upper_bound(times_, kSlow);
    lucent::info("pace", "{} frames: middle {:.1f} ms, slowest 1% {:.1f}, longest {:.1f}, {} slow",
                 times_.size(), times_[times_.size() / 2], times_[times_.size() * 99 / 100],
                 times_.back(), slow);
    times_.clear();
  }

  Clock::time_point last_;
  std::vector<double> times_;
};

} // namespace z3d::app
