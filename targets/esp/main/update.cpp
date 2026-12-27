#include "update.hpp"

#include <cstring>
#include <json.hpp>

#include "esp_app_desc.h"
#include "esp_app_format.h"
#include "esp_log.h"
#include "mbedtls/base64.h"

using nlohmann::json;

static std::string text(const json& j, const char* key) {
    auto it = j.find(key);
    return it != j.end() && it->is_string() ? it->get<std::string>() : std::string{};
}
static int64_t number(const json& j, const char* key) {
    auto it = j.find(key);
    return it != j.end() && it->is_number_integer() ? it->get<int64_t>() : -1;
}

void Update::answer(bool ok, const std::string& reason, bool done) {
    core_.send_raw("ota_ack", json{{"ok", ok}, {"next", written_}, {"done", done}, {"reason", reason}}.dump());
}

void Update::cancel() {
    if (handle_) { esp_ota_abort(handle_); mbedtls_sha256_free(&hash_); }
    handle_ = 0;
    slot_ = nullptr;
    if (core_.device.mode == deskbar::Mode::updating) core_.device.mode = deskbar::Mode::normal;
}

void Update::fail(const std::string& reason) {
    ESP_LOGE("update", "%s", reason.c_str());
    answer(false, reason);
    cancel();
}

void Update::receive(const std::string& type, const std::string& line) {
    const json j = json::parse(line, nullptr, false);
    if (type == "ota_begin") {
        cancel();
        written_ = 0;
        slot_ = esp_ota_get_next_update_partition(nullptr);
        const auto size = number(j, "size");
        expected_ = text(j, "sha256");
        if (text(j, "board") != core_.device.board) return fail("This file is for another display.");
        if (!slot_ || size < 1024 || size > static_cast<int64_t>(slot_->size)) return fail("This file does not fit.");
        if (expected_.size() != 64) return fail("The checksum is missing.");
        if (esp_ota_begin(slot_, OTA_WITH_SEQUENTIAL_WRITES, &handle_) != ESP_OK) { handle_ = 0; return fail("The display could not prepare its storage."); }
        size_ = static_cast<size_t>(size);
        mbedtls_sha256_init(&hash_);
        mbedtls_sha256_starts(&hash_, 0);
        core_.device.mode = deskbar::Mode::updating;
        core_.device.progress = 0;
        answer(true);
    } else if (!handle_) {
        fail("No update is in progress.");
    } else if (type == "ota_chunk") {
        const auto data = text(j, "data");
        std::string bytes(data.size() / 4 * 3 + 3, '\0');
        size_t n = 0;
        if (number(j, "offset") != static_cast<int64_t>(written_)) return fail("Part of the update was missed.");
        if (mbedtls_base64_decode(reinterpret_cast<uint8_t*>(bytes.data()), bytes.size(), &n, reinterpret_cast<const uint8_t*>(data.data()), data.size()) != 0 ||
            !n || n > size_ - written_) return fail("Part of the update was damaged.");
        if (written_ == 0) {  // Check what the file itself says before writing it.
            esp_app_desc_t about;
            constexpr size_t at = sizeof(esp_image_header_t) + sizeof(esp_image_segment_header_t);
            if (n < at + sizeof about) return fail("This is not Deskbar firmware.");
            std::memcpy(&about, bytes.data() + at, sizeof about);
            if (about.magic_word != ESP_APP_DESC_MAGIC_WORD || std::strncmp(about.project_name, esp_app_get_description()->project_name, sizeof about.project_name))
                return fail("This file is for another display.");
        }
        if (esp_ota_write(handle_, bytes.data(), n) != ESP_OK) return fail("The display could not write the update.");
        mbedtls_sha256_update(&hash_, reinterpret_cast<const uint8_t*>(bytes.data()), n);
        written_ += n;
        core_.device.progress = static_cast<int>(written_ * 100 / size_);
        answer(true);
    } else if (type == "ota_end") {
        uint8_t digest[32];
        char hex[65];
        mbedtls_sha256_finish(&hash_, digest);
        for (int i = 0; i < 32; ++i) std::snprintf(hex + i * 2, 3, "%02x", digest[i]);
        if (written_ != size_ || expected_ != hex) return fail("The update did not arrive intact.");
        mbedtls_sha256_free(&hash_);
        const auto result = esp_ota_end(handle_);  // Verifies the image and its signature.
        handle_ = 0;
        if (result != ESP_OK) return fail("The signature does not match this display's firmware.");
        if (esp_ota_set_boot_partition(slot_) != ESP_OK) return fail("The display could not select the update.");
        answer(true, {}, true);
        restart = true;
    }
}
