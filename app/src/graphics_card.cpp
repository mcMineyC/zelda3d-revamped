#include "graphics_card.hpp"

#if !defined(__APPLE__) && !defined(__ANDROID__)
#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>

#include "common/settings.h"

#include <SDL3/SDL.h>
#include <SDL3/SDL_vulkan.h>
#include <lucent/log.h>

#include <array>
#include <cstdint>
#include <span>
#include <vector>
#endif

#ifdef _WIN32
// What NVIDIA's and AMD's laptop drivers read of a program that wants the faster card.
extern "C" {
__declspec(dllexport) unsigned long NvOptimusEnablement = 1;
__declspec(dllexport) int AmdPowerXpressRequestHighPerformance = 1;
}
#endif

namespace z3d::app {

#if defined(__APPLE__) || defined(__ANDROID__)
void chooseGraphicsCard() {
}
#else
namespace {

// The least the core takes (its TargetVulkanApiVersion).
constexpr uint32_t kLeastVulkan = VK_API_VERSION_1_1;

struct Card {
  VkPhysicalDeviceType type;
  uint32_t vulkan;
};

// The first discrete card the core takes, else the first of all.
constexpr uint32_t preferred(std::span<const Card> cards) {
  for (uint32_t i = 0; i < cards.size(); ++i) {
    if (cards[i].type == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU && cards[i].vulkan >= kLeastVulkan) {
      return i;
    }
  }
  return 0;
}

constexpr Card kIntegrated{VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU, VK_API_VERSION_1_3};
constexpr Card kDiscrete{VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU, VK_API_VERSION_1_3};
constexpr Card kOldDiscrete{VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU, VK_API_VERSION_1_0};
static_assert(preferred(std::array{kIntegrated, kDiscrete}) == 1);
static_assert(preferred(std::array{kDiscrete, kIntegrated}) == 0);
static_assert(preferred(std::array{kDiscrete, kDiscrete}) == 0);
static_assert(preferred(std::array{kIntegrated}) == 0);
static_assert(preferred(std::array{kIntegrated, kOldDiscrete}) == 0);
static_assert(preferred({}) == 0);

template <typename F>
F function(PFN_vkGetInstanceProcAddr get, VkInstance instance, const char *name) {
  // NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast)
  return reinterpret_cast<F>(get(instance, name));
}

// The cards in the loader's order, which the core's index counts in.
std::vector<VkPhysicalDeviceProperties> cards(PFN_vkGetInstanceProcAddr get) {
  const auto create = function<PFN_vkCreateInstance>(get, nullptr, "vkCreateInstance");
  VkApplicationInfo app{};
  app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
  app.apiVersion = kLeastVulkan;
  VkInstanceCreateInfo info{};
  info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
  info.pApplicationInfo = &app;
  VkInstance instance = nullptr;
  if (create == nullptr || create(&info, nullptr, &instance) != VK_SUCCESS) {
    return {};
  }
  const auto list =
      function<PFN_vkEnumeratePhysicalDevices>(get, instance, "vkEnumeratePhysicalDevices");
  const auto describe =
      function<PFN_vkGetPhysicalDeviceProperties>(get, instance, "vkGetPhysicalDeviceProperties");
  const auto destroy = function<PFN_vkDestroyInstance>(get, instance, "vkDestroyInstance");
  std::vector<VkPhysicalDeviceProperties> found;
  uint32_t count = 0;
  if (list(instance, &count, nullptr) == VK_SUCCESS && count > 0) {
    std::vector<VkPhysicalDevice> devices(count);
    if (list(instance, &count, devices.data()) == VK_SUCCESS) {
      found.resize(count);
      for (uint32_t i = 0; i < count; ++i) {
        describe(devices[i], &found[i]);
      }
    }
  }
  destroy(instance, nullptr);
  return found;
}

} // namespace

void chooseGraphicsCard() {
  Settings::values.physical_device = 0;
  if (!SDL_Vulkan_LoadLibrary(nullptr)) {
    lucent::warn("z3d", "graphics cards not listed: {}", SDL_GetError());
    return;
  }
  // NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast)
  const auto found = cards(
      reinterpret_cast<PFN_vkGetInstanceProcAddr>(SDL_Vulkan_GetVkGetInstanceProcAddr()));
  SDL_Vulkan_UnloadLibrary();
  if (found.empty()) {
    lucent::warn("z3d", "no graphics card listed");
    return;
  }
  std::vector<Card> kinds;
  for (const VkPhysicalDeviceProperties &card : found) {
    kinds.push_back({card.deviceType, card.apiVersion});
  }
  const uint32_t chosen = preferred(kinds);
  for (uint32_t i = 0; i < found.size(); ++i) {
    lucent::info("z3d", "graphics card {}: {}{}", i,
                 static_cast<const char *>(found[i].deviceName),
                 i == chosen ? " (used)" : "");
  }
  Settings::values.physical_device = chosen;
}
#endif

} // namespace z3d::app
