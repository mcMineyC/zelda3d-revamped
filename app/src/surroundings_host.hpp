// What stands round the 3D scene and its picture does not tell, for the core's shading of it
// (Settings::SceneSurroundings): the water boxes of the scene's collision and the point lights of
// the play state's light list, its view and the time of day, read when the core shades a picture.
#pragma once

#include <vector>
#include <memory>
#include <array>
#include <cstdint>
#include <filesystem>
#include <optional>

namespace Settings {
struct SceneSurroundings;
}

namespace z3d::app {

class Emulator;

class SurroundingsHost {
public:
  // Without the "surroundings_" keys in the manifest's "interpolation" table there are none.
  SurroundingsHost(const Emulator &emulator, const std::filesystem::path &manifest);
  ~SurroundingsHost();
  SurroundingsHost(const SurroundingsHost &) = delete;
  SurroundingsHost &operator=(const SurroundingsHost &) = delete;
  SurroundingsHost(SurroundingsHost &&) = delete;
  SurroundingsHost &operator=(SurroundingsHost &&) = delete;

private:
  // Guest addresses and offsets: the global with the play state's pointer, then in the play state,
  // the collision header, a light's node and its info; `time` is the clock's own address.
  struct Layout {
    uint32_t play;
    uint32_t collision;
    uint32_t room;
    uint32_t waterCount;
    uint32_t water;
    uint32_t polygonCount;
    uint32_t vertices;
    uint32_t polygons;
    uint32_t surfaces;
    uint32_t lights;
    uint32_t lightInfo;
    uint32_t lightNext;
    uint32_t lightPosition;
    uint32_t lightColor;
    uint32_t lightRadius;
    uint32_t time;
    uint32_t viewEye;
    uint32_t viewAt;
    uint32_t viewUp;
  };

  template <typename T> [[nodiscard]] T read(uint32_t address) const;
  [[nodiscard]] Settings::SceneSurroundings look() const;
  void addWater(uint32_t play, Settings::SceneSurroundings &out) const;
  void addIce(uint32_t play, Settings::SceneSurroundings &out) const;
  void addLights(uint32_t play, Settings::SceneSurroundings &out) const;

  const Emulator &emulator_;
  std::optional<Layout> layout_;
  // The ice of the scene whose collision is at this header, with its count and lists: read once.
  mutable std::array<uint32_t, 5> iceOf_{};
  using Triangle = std::array<std::array<float, 3>, 3>;
  mutable std::shared_ptr<const std::vector<Triangle>> ice_;
};

} // namespace z3d::app
