#pragma once
#include <string>

#include "core.hpp"
#include "esp_ota_ops.h"
#include "mbedtls/sha256.h"

// Receives a new version into the unused slot. ESP-IDF checks its signature before it can start.
class Update {
public:
    explicit Update(deskbar::Core& core) : core_(core) {}
    void receive(const std::string& type, const std::string& line);
    void cancel();
    bool restart = false;

private:
    void answer(bool ok, const std::string& reason = {}, bool done = false);
    void fail(const std::string& reason);
    deskbar::Core& core_;
    esp_ota_handle_t handle_ = 0;
    const esp_partition_t* slot_ = nullptr;
    size_t size_ = 0, written_ = 0;
    std::string expected_;
    mbedtls_sha256_context hash_;
};
