#include "game_options.hpp"

#include "emulator.hpp"
#include "pad_input.hpp"

#include "common/settings.h"
#include "core/3ds.h"

#include <lucent/json.h>
#include <lucent/log.h>
#include <lucent/text.h>

#include <algorithm>
#include <array>
#include <format>
#include <fstream>
#include <iterator>
#include <optional>
#include <stdexcept>
#include <string_view>
#include <utility>
#include <vector>

namespace z3d::app {
namespace {

constexpr const char *kTexturesId = "textures";
constexpr const char *kWidescreenId = "widescreen";
constexpr const char *kResolutionId = "resolution";
constexpr const char *kShadingId = "shading";
constexpr const char *kTracingId = "tracing";
constexpr const char *kBouncesId = "bounces";
constexpr const char *kDetailId = "shading_detail";
constexpr const char *kAdaptId = "adapt_quality";
// "Auto" (what suits the traced light), then 1 to this.
constexpr uint8_t kMostBounces = 8;
// "Auto" (the launch's scale), then 1x to this.
constexpr uint8_t kMaxResolution = 10;
constexpr const char *kHudSizeId = "hud_size";
constexpr const char *kHudOpacityId = "hud_opacity";
// The HUD's sizes and opacities, the default of each its 1; past 1.5 the D-pad meets the keys.
constexpr std::array kHudSizes{0.5, 0.75, 1.0, 1.25, 1.5};
constexpr std::array kHudOpacities{0.25, 0.5, 0.75, 1.0};
constexpr double kPercent = 100.0;
constexpr std::string_view kMouseScale = "mouse_scale";
constexpr std::string_view kFrameInterpolation = "frame_interpolation";
constexpr std::string_view kOcarinaMicrophone = "ocarina_microphone";
// The group of the app's own options.
constexpr const char *kDisplay = "Display";
// Its submenus, which the patches' options (patch/<game>/options.toml) join by name.
constexpr const char *kPictureGroup = "Picture";
constexpr const char *kHudGroup = "HUD and menus";
constexpr const char *kWorldGroup = "World";

// What a visual quality sets: the options that cost the most to draw. Every pass of the game is
// drawn at the resolution, the texture pack is most of the video memory, frame interpolation runs
// the game's draw twice, and ivy is drawn a leaf at a time.
constexpr std::array<std::string_view, 4> kQualityOptions{kResolutionId, kTexturesId,
                                                          kFrameInterpolation, "climbing_vines"};
struct Quality {
  const char *label;
  // A choice of each of kQualityOptions, in their order.
  std::array<uint8_t, kQualityOptions.size()> values;
};
// High is what the options start at, so nobody's picture changes until they pick another. Its Auto
// resolution is the window's own, 5x in 1080p; Ultra draws more than such a screen shows and scales
// it down. A preset's resolution is its own, so no two are alike in a game without the others.
constexpr std::array kQualities{Quality{"Low", {2, 0, 0, 0}}, Quality{"Medium", {3, 1, 1, 1}},
                                Quality{"High", {0, 1, 1, 1}}, Quality{"Ultra", {8, 1, 1, 1}}};
// The choice after the presets: the options are at none of them.
constexpr size_t kCustomQuality = kQualities.size();

// How each game's 3D scenes are shaded by the shading's choices after "Original", which leaves them
// alone. Majora's Mask is the darker game, and is shaded further.
struct Shading {
  const char *label;
  Settings::SceneShading ocarina;
  Settings::SceneShading majora;
};
constexpr std::array kShadings{
    Shading{.label = "Enhanced",
            .ocarina = {.occlusion = 0.65F, .shadow = 0.55F, .relief = 0.22F, .glow = 0.25F,
                   .contrast = 0.12F, .saturation = 1.04F, .tone = 0.25F, .vignette = 0.0F,
                   .reflection = 0.7F, .shafts = 0.2F, .mist = 0.08F, .lamps = 0.5F,
                   .metal = 0.6F, .bounce = 0.35F, .night = 0.4F, .trace = 0, .bounces = 0, .detail = 1, .mirrors = true,
                   .adapt = false},
            .majora = {.occlusion = 0.75F, .shadow = 0.6F, .relief = 0.26F, .glow = 0.35F,
                   .contrast = 0.18F, .saturation = 1.0F, .tone = 0.4F, .vignette = 0.08F,
                   .reflection = 0.8F, .shafts = 0.35F, .mist = 0.18F, .lamps = 0.65F,
                   .metal = 0.7F, .bounce = 0.4F, .night = 0.55F, .trace = 0, .bounces = 0, .detail = 1, .mirrors = true,
                   .adapt = false}},
    Shading{.label = "Moody",
            .ocarina = {.occlusion = 0.9F, .shadow = 0.75F, .relief = 0.34F, .glow = 0.45F,
                   .contrast = 0.3F, .saturation = 0.96F, .tone = 0.6F, .vignette = 0.16F,
                   .reflection = 0.9F, .shafts = 0.4F, .mist = 0.22F, .lamps = 0.8F,
                   .metal = 0.85F, .bounce = 0.5F, .night = 0.75F, .trace = 0, .bounces = 0, .detail = 1, .mirrors = true,
                   .adapt = false},
            .majora = {.occlusion = 1.0F, .shadow = 0.85F, .relief = 0.42F, .glow = 0.65F,
                   .contrast = 0.42F, .saturation = 0.9F, .tone = 1.0F, .vignette = 0.28F,
                   .reflection = 1.0F, .shafts = 0.85F, .mist = 0.6F, .lamps = 1.0F,
                   .metal = 1.0F, .bounce = 0.6F, .night = 1.0F, .trace = 0, .bounces = 0, .detail = 1, .mirrors = true,
                   .adapt = false}}};
constexpr std::string_view kMajoraTitle = "0004000000125500";

std::vector<std::string> switchChoices() {
  return {"Off", "On"};
}

std::optional<lucent::json::Value> readJson(const std::filesystem::path &path) {
  std::ifstream file(path);
  if (!file) {
    return std::nullopt;
  }
  const std::string text((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
  std::string error;
  auto document = lucent::json::parse(text, error);
  if (!document) {
    throw std::runtime_error(path.string() + " is not JSON " + error);
  }
  return document;
}

} // namespace

GameOptions::GameOptions(const GameSetup &setup, const Files &files)
    : setup_(setup), stored_(files.stored) {
  const std::filesystem::path &manifest = files.manifest;
  bool hud = false;
  if (const auto document = readJson(manifest)) {
    hud = document->find("hud") != nullptr;
    const lucent::json::Value *address = document->find("address");
    const lucent::json::Value *options = document->find("options");
    const auto start = address != nullptr ? address->integer() : std::nullopt;
    if (!start || options == nullptr || options->array() == nullptr) {
      throw std::runtime_error(manifest.string() + " wants \"address\" and \"options\"");
    }
    address_ = static_cast<uint32_t>(*start);
    for (const lucent::json::Value &entry : *options->array()) {
      const lucent::json::Value *id = entry.find("id");
      const lucent::json::Value *label = entry.find("label");
      const lucent::json::Value *category = entry.find("category");
      const lucent::json::Value *fallback = entry.find("default");
      if (id == nullptr || id->string() == nullptr || label == nullptr ||
          label->string() == nullptr || category == nullptr || category->string() == nullptr ||
          fallback == nullptr) {
        throw std::runtime_error(manifest.string() +
                                 ": an option wants id, label, category and default");
      }
      // A switch is on or off by default; a choice of scales starts on one of them.
      std::vector<std::string> choices = switchChoices();
      std::vector<double> scales;
      std::vector<std::string> layers;
      std::optional<int64_t> value;
      if (const lucent::json::Value *list = entry.find("scales");
          list != nullptr && list->array() != nullptr) {
        choices.clear();
        for (const lucent::json::Value &scale : *list->array()) {
          if (!scale.real()) {
            throw std::runtime_error(manifest.string() + ": " + *id->string() +
                                     "'s scales are numbers");
          }
          scales.push_back(*scale.real());
          choices.push_back(std::format("{}x", scales.back()));
        }
        value = fallback->integer();
      } else if (const lucent::json::Value *list = entry.find("choices");
                 list != nullptr && list->array() != nullptr) {
        choices.clear();
        for (const lucent::json::Value &choice : *list->array()) {
          if (choice.string() == nullptr) {
            throw std::runtime_error(manifest.string() + ": " + *id->string() +
                                     "'s choices are labels");
          }
          choices.push_back(*choice.string());
        }
        value = fallback->integer();
      } else if (const lucent::json::Value *list = entry.find("layers");
                 list != nullptr && list->array() != nullptr) {
        // Off, then each layer by its label.
        choices.resize(1);
        for (const lucent::json::Value &layer : *list->array()) {
          const lucent::json::Value *name = layer.find("label");
          const lucent::json::Value *folder = layer.find("folder");
          if (name == nullptr || name->string() == nullptr || folder == nullptr ||
              folder->string() == nullptr) {
            throw std::runtime_error(manifest.string() + ": " + *id->string() +
                                     "'s layers want a label and a folder");
          }
          choices.push_back(*name->string());
          layers.push_back(*folder->string());
        }
        value = fallback->integer();
      } else if (fallback->boolean() != nullptr) {
        value = *fallback->boolean() ? 1 : 0;
      }
      if (!value || *value < 0 || static_cast<size_t>(*value) >= choices.size()) {
        throw std::runtime_error(manifest.string() + ": " + *id->string() +
                                 "'s default is not one of its choices");
      }
      const lucent::json::Value *group = entry.find("group");
      const lucent::json::Value *pad = entry.find("pad");
      const bool onPad = pad != nullptr && pad->string() != nullptr;
      const lucent::json::Value *app = entry.find("app");
      const bool onApp = app != nullptr && app->string() != nullptr;
      const lucent::json::Value *hidden = entry.find("hidden");
      const bool isHidden = hidden != nullptr && hidden->boolean() != nullptr && *hidden->boolean();
      const bool inBlock = !onPad && !onApp && layers.empty();
      if (inBlock && blockCount_ != items_.size()) {
        throw std::runtime_error(manifest.string() + ": the patch's options come before the app's");
      }
      items_.push_back(
          {*id->string(), *label->string(), *category->string(),
           group != nullptr && group->string() != nullptr ? *group->string() : std::string(),
           std::move(choices), static_cast<uint8_t>(*value), onPad ? *pad->string() : std::string(),
           std::move(scales), std::move(layers), onApp ? *app->string() : std::string(), isHidden});
      blockCount_ += inBlock ? 1 : 0;
    }
  }
  Option quality;
  quality.id = kVisualQualityId;
  quality.label = "Visual quality";
  quality.category = kDisplay;
  for (const Quality &each : kQualities) {
    quality.choices.emplace_back(each.label);
  }
  quality.choices.emplace_back("Custom");
  quality_ = items_.size();
  items_.push_back(std::move(quality));
  Option resolution;
  resolution.id = kResolutionId;
  resolution.label = "Resolution";
  resolution.category = kDisplay;
  resolution.group = kPictureGroup;
  resolution.choices.emplace_back("Auto");
  for (uint8_t scale = 1; scale <= kMaxResolution; ++scale) {
    resolution.choices.push_back(std::format("{}x ({}p)", scale, scale * Core::kScreenTopHeight));
  }
  items_.push_back(std::move(resolution));
  Option shading;
  shading.id = kShadingId;
  shading.label = "Shading";
  shading.category = kDisplay;
  shading.group = kPictureGroup;
  shading.choices.emplace_back("Original");
  for (const Shading &each : kShadings) {
    shading.choices.emplace_back(each.label);
  }
  items_.push_back(std::move(shading));
  Option tracing;
  tracing.id = kTracingId;
  tracing.label = "Traced light";
  tracing.category = kDisplay;
  tracing.group = kPictureGroup;
  // By Settings::SceneShading's trace. It is part of the shading: with that on Original it is off.
  tracing.choices = {"Off", "On screen", "Path traced"};
  tracing.value = 1;
  items_.push_back(std::move(tracing));
  Option bounces;
  bounces.id = kBouncesId;
  bounces.label = "Bounces per picture";
  bounces.category = kDisplay;
  bounces.group = kPictureGroup;
  // By Settings::SceneShading's bounces. With the traced light off it does nothing.
  bounces.choices.emplace_back("Auto");
  for (uint8_t count = 1; count <= kMostBounces; ++count) {
    bounces.choices.push_back(std::format("{}", count));
  }
  items_.push_back(std::move(bounces));
  Option detail;
  detail.id = kDetailId;
  detail.label = "Shading detail";
  detail.category = kDisplay;
  detail.group = kPictureGroup;
  // By Settings::SceneShading's detail, from its 1 on.
  detail.choices = {"Normal", "High"};
  items_.push_back(std::move(detail));
  Option adapt;
  adapt.id = kAdaptId;
  adapt.label = "Dynamically adjust quality";
  adapt.category = kDisplay;
  adapt.group = kPictureGroup;
  adapt.choices = switchChoices();
  items_.push_back(std::move(adapt));
  if (hud) {
    Option size;
    size.id = kHudSizeId;
    size.label = "HUD size";
    size.category = kDisplay;
    size.group = kHudGroup;
    for (const double scale : kHudSizes) {
      size.scales.push_back(scale);
      size.choices.push_back(std::format("{}x", scale));
    }
    size.value = static_cast<uint8_t>(std::ranges::find(kHudSizes, 1.0) - kHudSizes.begin());
    items_.push_back(std::move(size));
    Option opacity;
    opacity.id = kHudOpacityId;
    opacity.label = "HUD opacity";
    opacity.category = kDisplay;
    opacity.group = kHudGroup;
    for (const double share : kHudOpacities) {
      opacity.scales.push_back(share);
      opacity.choices.push_back(std::format("{}%", share * kPercent));
    }
    opacity.value = static_cast<uint8_t>(kHudOpacities.size() - 1);
    items_.push_back(std::move(opacity));
  }
  if (setup_.customTextures) {
    items_.push_back({kTexturesId,
                      "Texture pack",
                      kDisplay,
                      kWorldGroup,
                      switchChoices(),
                      1,
                      {},
                      {},
                      {},
                      {},
                      false});
  }
  if (const auto document = stored_.empty() ? std::nullopt : readJson(stored_)) {
    for (Option &item : items_) {
      const lucent::json::Value *value = item.hidden ? nullptr : document->find(item.id);
      const auto choice = value != nullptr ? value->integer() : std::nullopt;
      if (choice && *choice >= 0 && static_cast<size_t>(*choice) < item.choices.size()) {
        item.value = static_cast<uint8_t>(*choice);
      }
    }
  }
  readQuality();
}

GameOptions::Look GameOptions::lookOf(size_t quality) const {
  Look look;
  for (size_t i = 0; i < kQualityOptions.size(); ++i) {
    const auto found = std::ranges::find(items_, kQualityOptions[i], &Option::id);
    if (found != items_.end()) {
      look.emplace_back(found - items_.begin(), kQualities.at(quality).values[i]);
    }
  }
  return look;
}

void GameOptions::readQuality() {
  const auto shown = [this](const std::pair<size_t, uint8_t> &each) {
    return items_[each.first].value == each.second;
  };
  size_t quality = 0;
  while (quality < kCustomQuality && !std::ranges::all_of(lookOf(quality), shown)) {
    ++quality;
  }
  items_[quality_].value = static_cast<uint8_t>(quality);
  if (quality == kCustomQuality) {
    custom_ = lookOf(0);
    for (auto &[index, value] : *custom_) {
      value = items_[index].value;
    }
  }
}

bool GameOptions::setQuality(size_t quality) {
  if (quality == kCustomQuality && !custom_) {
    return false;
  }
  for (const auto &[index, value] : quality == kCustomQuality ? *custom_ : lookOf(quality)) {
    items_[index].value = value;
  }
  items_[quality_].value = static_cast<uint8_t>(quality);
  save();
  return true;
}

void GameOptions::step(size_t index, Step step) {
  Option &item = items_.at(index);
  // Custom is a choice only while there is one to go back to.
  const bool noCustom = index == quality_ && !custom_;
  const auto count = static_cast<int>(item.choices.size()) - (noCustom ? 1 : 0);
  const auto value = static_cast<uint8_t>((item.value + count + static_cast<int>(step)) % count);
  if (index == quality_) {
    (void)setQuality(value);
    return;
  }
  item.value = value;
  readQuality();
  save();
}

bool GameOptions::set(std::string_view id, uint8_t value) {
  for (Option &item : items_) {
    if (item.id == id && value < item.choices.size()) {
      if (id == kVisualQualityId) {
        return setQuality(value);
      }
      item.value = value;
      readQuality();
      save();
      return true;
    }
  }
  return false;
}

GameSetup GameOptions::setup() const {
  GameSetup result = setup_;
  for (const Option &item : items_) {
    if (item.id == kResolutionId && item.value != 0) {
      result.resolution = item.value;
    } else if (item.id == kWidescreenId) {
      result.widescreen = item.value != 0;
    } else if (item.id == kTexturesId) {
      result.customTextures = item.value != 0;
    } else if (!item.layers.empty() && item.value != 0) {
      result.romfsLayers.push_back(item.layers.at(item.value - 1));
    }
  }
  return result;
}

HudLook GameOptions::hudLook() const {
  HudLook look;
  for (const Option &item : items_) {
    if (item.id == kHudSizeId) {
      look.size = static_cast<float>(item.scales.at(item.value));
    } else if (item.id == kHudOpacityId) {
      look.opacity = static_cast<float>(item.scales.at(item.value));
    }
  }
  return look;
}

std::string_view GameOptions::choice(std::string_view id) const {
  const auto found = std::ranges::find(items_, id, &Option::id);
  return found != items_.end() ? std::string_view(found->choices.at(found->value))
                               : std::string_view();
}

bool GameOptions::appSwitch(std::string_view owner) const {
  return std::ranges::any_of(items_, [owner](const Option &item) {
    return item.app == owner && item.value != 0;
  });
}

bool GameOptions::frameInterpolation() const {
  return appSwitch(kFrameInterpolation);
}

bool GameOptions::ocarinaMicrophone() const {
  return appSwitch(kOcarinaMicrophone);
}

void GameOptions::apply(Emulator &emulator, PadInput &pad) const {
  double mouseScale = 1.0;
  for (const Option &item : items_) {
    if (item.pad == kMouseScale) {
      mouseScale = item.scales.at(item.value);
    }
  }
  pad.scaleMouse(mouseScale);
  // The manifest sits in the mod folder named by the title ID.
  const std::string title = setup_.options.parent_path().filename().string();
  pad.bindGame(title);
  const auto shading = std::ranges::find(items_, kShadingId, &Option::id);
  if (shading->value == 0) {
    Settings::values.scene_shading.reset();
  } else {
    const Shading &chosen = kShadings.at(shading->value - 1U);
    Settings::values.scene_shading = title == kMajoraTitle ? chosen.majora : chosen.ocarina;
    Settings::values.scene_shading->trace =
        std::ranges::find(items_, kTracingId, &Option::id)->value;
    Settings::values.scene_shading->bounces =
        std::ranges::find(items_, kBouncesId, &Option::id)->value;
    Settings::values.scene_shading->detail =
        std::ranges::find(items_, kDetailId, &Option::id)->value + 1U;
    Settings::values.scene_shading->adapt =
        std::ranges::find(items_, kAdaptId, &Option::id)->value != 0;
  }
  if (blockCount_ == 0) {
    return;
  }
  std::vector<uint8_t> block;
  block.reserve(blockCount_);
  for (size_t i = 0; i < blockCount_; ++i) {
    block.push_back(items_[i].value);
  }
  if (!emulator.write(address_, block)) {
    throw std::runtime_error("the patch's options block is not mapped in the running game");
  }
  lucent::info("z3d", "wrote {} patch options", block.size());
}

void GameOptions::save() const {
  if (stored_.empty()) {
    return;
  }
  // What the file holds beside these stays: until the game's set is made again after an update, its
  // patch's options are not known here.
  std::vector<std::pair<std::string, int64_t>> others;
  if (const auto document = readJson(stored_); document && document->object() != nullptr) {
    for (const auto &[id, value] : *document->object()) {
      if (const auto choice = value.integer();
          choice && std::ranges::find(items_, id, &Option::id) == items_.end()) {
        others.emplace_back(id, *choice);
      }
    }
  }
  std::filesystem::create_directories(stored_.parent_path());
  std::ofstream file(stored_);
  file << "{";
  const char *between = "\n";
  for (const Option &item : items_) {
    // The quality is read off the options it sets, which are here.
    if (!item.hidden && item.id != kVisualQualityId) {
      file << between << "  \"" << item.id << "\": " << static_cast<int>(item.value);
      between = ",\n";
    }
  }
  for (const auto &[id, value] : others) {
    file << between << "  " << lucent::text::json_quote(id) << ": " << value;
    between = ",\n";
  }
  file << "\n}\n";
  if (!file) {
    throw std::runtime_error("cannot write " + stored_.string());
  }
}

} // namespace z3d::app
