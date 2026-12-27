#include "store.hpp"

#include "esp_random.h"
#include "nvs.h"
#include "nvs_flash.h"

namespace store {
static nvs_handle_t handle;

bool start() {
    bool intact = true;
    if (nvs_flash_init() != ESP_OK) {
        intact = false;
        nvs_flash_erase();
        if (nvs_flash_init() != ESP_OK) return false;
    }
    nvs_open("deskbar", NVS_READWRITE, &handle);
    return intact;
}

std::string get(const char* key) {
    size_t size = 0;
    if (!handle || nvs_get_blob(handle, key, nullptr, &size) != ESP_OK) return {};
    std::string out(size, '\0');
    return nvs_get_blob(handle, key, out.data(), &size) == ESP_OK ? out : std::string{};
}

bool set(const char* key, const std::string& value) {
    if (!handle) return false;
    if (get(key) == value) return true;  // Saves flash wear.
    return nvs_set_blob(handle, key, value.data(), value.size()) == ESP_OK && nvs_commit(handle) == ESP_OK;
}

bool works() {
    const auto value = std::to_string(esp_random());
    return set("check", value) && get("check") == value;
}

bool erase_all() {
    if (handle) nvs_close(handle);
    handle = 0;
    return nvs_flash_deinit() == ESP_OK && nvs_flash_erase() == ESP_OK;
}
}  // namespace store
