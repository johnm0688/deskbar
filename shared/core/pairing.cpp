#include "pairing.hpp"

#include <array>
#include <cstdio>
#include <json.hpp>

namespace deskbar {
using nlohmann::json;

std::string sha256(const std::string& data) {
    static constexpr uint32_t k[64] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be,
        0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa,
        0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85,
        0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f,
        0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};
    std::array<uint32_t, 8> h{0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    std::string m = data + '\x80';
    while (m.size() % 64 != 56) m += '\0';
    const uint64_t bits = static_cast<uint64_t>(data.size()) * 8;
    for (int i = 7; i >= 0; --i) m += static_cast<char>(bits >> (i * 8));
    auto rotate = [](uint32_t x, int n) { return x >> n | x << (32 - n); };
    for (size_t at = 0; at < m.size(); at += 64) {
        uint32_t w[64];
        for (size_t i = 0; i < 16; ++i) {
            w[i] = 0;
            for (size_t b = 0; b < 4; ++b) w[i] = w[i] << 8 | static_cast<uint8_t>(m[at + i * 4 + b]);
        }
        for (size_t i = 16; i < 64; ++i)
            w[i] = w[i - 16] + (rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ w[i - 15] >> 3) + w[i - 7] +
                   (rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ w[i - 2] >> 10);
        auto v = h;
        for (size_t i = 0; i < 64; ++i) {
            const uint32_t t1 = v[7] + (rotate(v[4], 6) ^ rotate(v[4], 11) ^ rotate(v[4], 25)) + ((v[4] & v[5]) ^ (~v[4] & v[6])) + k[i] + w[i];
            const uint32_t t2 = (rotate(v[0], 2) ^ rotate(v[0], 13) ^ rotate(v[0], 22)) + ((v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2]));
            v = {t1 + t2, v[0], v[1], v[2], v[3] + t1, v[4], v[5], v[6]};
        }
        for (size_t i = 0; i < 8; ++i) h[i] += v[i];
    }
    std::string out;
    for (uint32_t x : h) for (int s = 24; s >= 0; s -= 8) out += static_cast<char>(x >> s);
    return out;
}

std::string Pairing::code(const std::string& mac, const std::string& display, const std::string& id) {
    const auto hash = sha256("deskbar-pair|" + mac + "|" + display + "|" + id);
    uint32_t n = 0;
    for (size_t i = 0; i < 4; ++i) n = n << 8 | static_cast<uint8_t>(hash[i]);
    char out[16];
    std::snprintf(out, sizeof out, "%03u %03u", static_cast<unsigned>(n % 1000000 / 1000), static_cast<unsigned>(n % 1000));
    return out;
}

bool Pairing::receive(const char* data, size_t size) {
    bool changed = false;
    for (size_t i = 0; i < size; ++i) {
        if (data[i] != '\n') {
            if (line_.size() < 2048) line_ += data[i];
            continue;
        }
        if (const auto at = line_.find("@DB "); at != std::string::npos) changed |= handle(line_.substr(at + 4));
        line_.clear();
    }
    return changed;
}

bool Pairing::handle(const std::string& text) {
    const json j = json::parse(text, nullptr, false);
    if (!j.is_object()) return false;
    auto get = [&](const char* key) { auto it = j.find(key); return it != j.end() && it->is_string() ? it->get<std::string>() : std::string{}; };
    auto hex = [](const std::string& s, size_t n) { return s.size() == n && s.find_first_not_of("0123456789abcdef") == std::string::npos; };
    const auto type = get("t");
    auto& d = core_.device;
    if (type == "hello" && hex(get("nonce"), 32) && d.mode != Mode::updating) {
        if (peer_ == get("nonce") && d.mode == Mode::pairing) return false;  // The Mac asks again until it hears back.
        if (d.mode != Mode::pairing) before_ = d.mode;
        peer_ = get("nonce");
        agreed_ = false;
        const auto mine = nonce_();
        d.code = code(peer_, mine, d.id);
        d.mode = Mode::pairing;
        write_("@DB " + json{{"t", "hello"}, {"id", d.id}, {"name", d.name}, {"board", d.board}, {"firmware", d.firmware},
                             {"width", d.width}, {"height", d.height}, {"dpi", d.dpi}, {"nonce", mine}}.dump() + "\n");
        return true;
    }
    if (d.mode != Mode::pairing) return false;
    if (type == "cancel") { finish(); return true; }
    if (type == "provision" && agreed_) {  // Nothing is accepted before the user agrees on this screen.
        Provision p{get("ssid"), get("password"), get("host"), get("key"), 0};
        if (auto it = j.find("port"); it != j.end() && it->is_number_integer()) p.port = it->get<int>();
        const bool valid = !p.ssid.empty() && p.ssid.size() <= 32 && p.password.size() <= 64 && !p.host.empty() && p.host.size() <= 200 &&
                           hex(p.key, 64) && p.port > 0 && p.port < 65536;
        if (valid && save_(p)) {
            write_("@DB {\"t\":\"saved\"}\n");
            before_ = Mode::normal;
        } else {
            write_("@DB {\"t\":\"cancel\"}\n");
        }
        finish();
        return true;
    }
    return false;
}

void Pairing::confirm(bool agreed) {
    if (core_.device.mode != Mode::pairing) return;
    agreed_ = agreed;
    write_(agreed ? "@DB {\"t\":\"agree\"}\n" : "@DB {\"t\":\"cancel\"}\n");
    if (!agreed) finish();
}

void Pairing::finish() {
    core_.device.mode = before_;
    core_.device.code.clear();
    peer_.clear();
    agreed_ = false;
}

}  // namespace deskbar
