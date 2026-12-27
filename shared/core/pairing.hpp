// The display's side of USB pairing. The Mac's side is PairingSession in the companion.
#pragma once
#include <functional>
#include <string>

#include "core.hpp"

namespace deskbar {

std::string sha256(const std::string& data);  // 32 raw bytes

struct Provision {
    std::string ssid, password, host, key;  // key: 64 hex digits
    int port = 0;
};

class Pairing {
public:
    // `nonce` returns 32 fresh hex digits. `save` returns false if storage failed.
    Pairing(Core& core, std::function<std::string()> nonce, std::function<void(const std::string&)> write,
            std::function<bool(const Provision&)> save)
        : core_(core), nonce_(std::move(nonce)), write_(std::move(write)), save_(std::move(save)) {}
    bool receive(const char* data, size_t size);  // true: something visible changed
    void confirm(bool agreed);                    // from the display's own buttons
    static std::string code(const std::string& mac, const std::string& display, const std::string& id);

private:
    bool handle(const std::string& json);
    void finish();
    Core& core_;
    std::function<std::string()> nonce_;
    std::function<void(const std::string&)> write_;
    std::function<bool(const Provision&)> save_;
    std::string line_, peer_;
    bool agreed_ = false;
    Mode before_ = Mode::setup;
};

}  // namespace deskbar
