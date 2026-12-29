#include "surroundings_host.hpp"

#include "emulator.hpp"

#include "common/settings.h"

#include <lucent/json.h>

#include <array>
#include <cstring>
#include <fstream>
#include <iterator>
#include <stdexcept>
#include <string>

namespace z3d::app {
namespace {

// More than either game's scenes and light pool hold: a list that long is not one.
constexpr uint32_t kMaxWater = 64;
constexpr int kMaxLights = 64;
// LightInfo.type of the sun and moon, which the picture's draws tell of.
constexpr uint8_t kDirectional = 1;

// WaterBox, the same in both games' decomps, and what its properties say (WATERBOX_*).
struct WaterBox {
  int16_t xMin;
  int16_t ySurface;
  int16_t zMin;
  int16_t xLength;
  int16_t zLength;
  uint16_t unused;
  uint32_t properties;
};
static_assert(sizeof(WaterBox) == 0x10);
constexpr uint32_t kRoomShift = 13;
constexpr uint32_t kRoomAll = 0x3F;
constexpr uint32_t kSkipped = 0x80000;
// A day on the games' clocks, from midnight.
constexpr float kDay = 0x10000;

} // namespace

SurroundingsHost::SurroundingsHost(const Emulator &emulator, const std::filesystem::path &manifest)
    : emulator_(emulator) {
  std::ifstream file(manifest);
  const std::string json((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
  std::string error;
  const auto document = lucent::json::parse(json, error);
  const lucent::json::Value *table = document ? document->find("interpolation") : nullptr;
  if (table == nullptr || table->find("surroundings_collision") == nullptr) {
    return;
  }
  const auto field = [&](const char *name) {
    const lucent::json::Value *value = table->find(name);
    const auto integer = value != nullptr ? value->integer() : std::nullopt;
    if (!integer) {
      throw std::runtime_error(manifest.string() + ": \"interpolation\" wants \"" + name + '"');
    }
    return static_cast<uint32_t>(*integer);
  };
  layout_ = Layout{.play = field("play"),
                   .collision = field("surroundings_collision"),
                   .room = field("surroundings_room"),
                   .waterCount = field("surroundings_water_count"),
                   .water = field("surroundings_water"),
                   .lights = field("surroundings_lights"),
                   .lightInfo = field("surroundings_light_info"),
                   .lightNext = field("surroundings_light_next"),
                   .lightPosition = field("surroundings_light_position"),
                   .lightColor = field("surroundings_light_color"),
                   .lightRadius = field("surroundings_light_radius"),
                   .time = field("surroundings_time"),
                   .viewEye = field("view_eye"),
                   .viewAt = field("view_at"),
                   .viewUp = field("view_up")};
  Settings::values.scene_surroundings = [this] {
    return look();
  };
}

SurroundingsHost::~SurroundingsHost() {
  if (layout_) {
    Settings::values.scene_surroundings = nullptr;
  }
}

// Zero where the process has no such page: a pointer that leads nowhere ends the look there.
template <typename T> T SurroundingsHost::read(uint32_t address) const {
  std::array<uint8_t, sizeof(T)> bytes{};
  T value{};
  if (emulator_.read(address, bytes)) {
    std::memcpy(&value, bytes.data(), sizeof(T));
  }
  return value;
}

Settings::SceneSurroundings SurroundingsHost::look() const {
  Settings::SceneSurroundings out;
  const auto play = read<uint32_t>(layout_->play);
  if (play != 0) {
    addWater(play, out);
    addLights(play, out);
    using Vector = std::array<float, 3>;
    out.camera = {.eye = read<Vector>(play + layout_->viewEye),
                  .at = read<Vector>(play + layout_->viewAt),
                  .up = read<Vector>(play + layout_->viewUp)};
    out.time = static_cast<float>(read<uint16_t>(layout_->time)) / kDay;
  }
  return out;
}

void SurroundingsHost::addWater(uint32_t play, Settings::SceneSurroundings &out) const {
  const auto header = read<uint32_t>(play + layout_->collision);
  if (header == 0) {
    return;
  }
  const uint32_t count = read<uint16_t>(header + layout_->waterCount);
  const auto boxes = read<uint32_t>(header + layout_->water);
  if (boxes == 0 || count > kMaxWater) {
    return;
  }
  const auto room = static_cast<uint32_t>(read<int8_t>(play + layout_->room));
  for (uint32_t i = 0; i < count; ++i) {
    const auto box = read<WaterBox>(boxes + i * static_cast<uint32_t>(sizeof(WaterBox)));
    const uint32_t in = (box.properties >> kRoomShift) & kRoomAll;
    if ((in != kRoomAll && in != room) || (box.properties & kSkipped) != 0 || box.xLength <= 0 ||
        box.zLength <= 0) {
      continue;
    }
    out.water.push_back({.low_x = static_cast<float>(box.xMin),
                         .low_z = static_cast<float>(box.zMin),
                         .high_x = static_cast<float>(box.xMin + box.xLength),
                         .high_z = static_cast<float>(box.zMin + box.zLength),
                         .height = static_cast<float>(box.ySurface)});
  }
}

void SurroundingsHost::addLights(uint32_t play, Settings::SceneSurroundings &out) const {
  auto node = read<uint32_t>(play + layout_->lights);
  for (int i = 0; node != 0 && i < kMaxLights; ++i) {
    const auto info = read<uint32_t>(node + layout_->lightInfo);
    if (info != 0 && read<uint8_t>(info) != kDirectional) {
      const auto color = read<std::array<uint8_t, 3>>(info + layout_->lightColor);
      const auto radius = read<int16_t>(info + layout_->lightRadius);
      if (radius > 0) {
        out.lamps.push_back({.position = read<std::array<float, 3>>(info + layout_->lightPosition),
                             .color = {static_cast<float>(color[0]) / 255.0F,
                                       static_cast<float>(color[1]) / 255.0F,
                                       static_cast<float>(color[2]) / 255.0F},
                             .radius = static_cast<float>(radius)});
      }
    }
    node = read<uint32_t>(node + layout_->lightNext);
  }
}

} // namespace z3d::app
