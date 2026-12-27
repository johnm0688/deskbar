#include "net.hpp"

#include <cstring>

#include "core.hpp"
#include "esp_event.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_tls.h"
#include "esp_transport.h"
#include "esp_transport_ssl.h"
#include "esp_transport_ws.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "mdns.h"
#include "panel.hpp"
#if CONFIG_DESKBAR_NETWORK_EMULATED
#include "esp_eth.h"
#include "esp_eth_mac_openeth.h"
#else
#include "esp_wifi.h"
#endif

static const char* tag = "net";
static int64_t now_ms() { return esp_timer_get_time() / 1000; }

struct NetEvents {
    static void ip(void* arg, esp_event_base_t, int32_t id, void* data) {
        auto& n = *static_cast<Net*>(arg);
        if (id == IP_EVENT_STA_GOT_IP || id == IP_EVENT_ETH_GOT_IP) {
            char text[16];
            esp_ip4addr_ntoa(&static_cast<ip_event_got_ip_t*>(data)->ip_info.ip, text, sizeof text);
            { std::lock_guard lock(n.mutex_); n.address_ = text; }
            n.say("");
            n.hurry_ = true;
            n.up_ = true;
        } else if (id == IP_EVENT_STA_LOST_IP || id == IP_EVENT_ETH_LOST_IP) {
            n.up_ = false;
        }
    }
#if CONFIG_DESKBAR_NETWORK_WIFI
    static void wifi(void* arg, esp_event_base_t, int32_t id, void* data) {
        auto& n = *static_cast<Net*>(arg);
        if (id == WIFI_EVENT_STA_START) {
            esp_wifi_connect();
        } else if (id == WIFI_EVENT_STA_DISCONNECTED) {
            n.up_ = false;
            const int reason = static_cast<wifi_event_sta_disconnected_t*>(data)->reason;
            ESP_LOGW(tag, "Wi-Fi lost, reason %d", reason);
            if (reason == WIFI_REASON_NO_AP_FOUND) n.say("Wi-Fi network not found");
            else if (reason == WIFI_REASON_AUTH_FAIL || reason == WIFI_REASON_4WAY_HANDSHAKE_TIMEOUT || reason == WIFI_REASON_HANDSHAKE_TIMEOUT)
                n.say("Wi-Fi password refused");
            else n.say("Wi-Fi lost");
        }
    }
#endif
};

void Net::start(Config config) {
    config_ = std::move(config);
    xTaskCreate(task, "net", 10 * 1024, this, 5, nullptr);
}
void Net::task(void* self) { static_cast<Net*>(self)->run(); }

void Net::post(Event event) {
    std::lock_guard lock(mutex_);
    if (in_.size() >= 64 && event.kind == Event::message) { drop_ = true; return; }  // Never skip a message silently.
    in_.push_back(std::move(event));
}
std::vector<Event> Net::take() {
    std::lock_guard lock(mutex_);
    std::vector<Event> out(std::make_move_iterator(in_.begin()), std::make_move_iterator(in_.end()));
    in_.clear();
    return out;
}
void Net::send(std::vector<std::string> lines) {
    std::lock_guard lock(mutex_);
    for (auto& line : lines) out_.push_back(std::move(line));
}
void Net::say(const std::string& note) { std::lock_guard lock(mutex_); note_ = note; }
std::string Net::note() { std::lock_guard lock(mutex_); return note_; }
std::string Net::address() { std::lock_guard lock(mutex_); return address_; }

void Net::bring_up() {
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, ESP_EVENT_ANY_ID, NetEvents::ip, this));
#if CONFIG_DESKBAR_NETWORK_EMULATED
    esp_netif_config_t netif_config = ESP_NETIF_DEFAULT_ETH();
    auto* netif = esp_netif_new(&netif_config);
    eth_mac_config_t mac_config = ETH_MAC_DEFAULT_CONFIG();
    eth_phy_config_t phy_config = ETH_PHY_DEFAULT_CONFIG();
    phy_config.autonego_timeout_ms = 100;
    esp_eth_config_t eth_config = ETH_DEFAULT_CONFIG(esp_eth_mac_new_openeth(&mac_config), esp_eth_phy_new_dp83848(&phy_config));
    esp_eth_handle_t eth = nullptr;
    ESP_ERROR_CHECK(esp_eth_driver_install(&eth_config, &eth));
    ESP_ERROR_CHECK(esp_netif_attach(netif, esp_eth_new_netif_glue(eth)));
    ESP_ERROR_CHECK(esp_eth_start(eth));
#else
    esp_netif_set_hostname(esp_netif_create_default_wifi_sta(), config_.id.c_str());
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&init));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, NetEvents::wifi, this));
    esp_wifi_set_storage(WIFI_STORAGE_RAM);  // The password is kept in one place only.
    wifi_config_t wifi = {};
    std::memcpy(wifi.sta.ssid, config_.ssid.data(), std::min(config_.ssid.size(), sizeof wifi.sta.ssid));
    std::memcpy(wifi.sta.password, config_.password.data(), std::min(config_.password.size(), sizeof wifi.sta.password));
    wifi.sta.threshold.authmode = config_.password.empty() ? WIFI_AUTH_OPEN : WIFI_AUTH_WPA2_PSK;
    wifi.sta.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;
    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &wifi));
    ESP_ERROR_CHECK(esp_wifi_start());
#endif
    if (mdns_init() == ESP_OK) mdns_hostname_set(config_.id.c_str());
}

// The Mac's address, or empty. Its .local name is tried first, then the service it advertises for this display.
std::string Net::resolve() {
    const auto& host = config_.host;
    if (host.size() < 7 || host.compare(host.size() - 6, 6, ".local") != 0) return host;
    char text[16] = "";
    esp_ip4_addr_t found = {};
    if (mdns_query_a(host.substr(0, host.size() - 6).c_str(), 2000, &found) == ESP_OK) return esp_ip4addr_ntoa(&found, text, sizeof text);
    mdns_result_t* results = nullptr;
    const auto name = config_.id.rfind("deskbar-", 0) == 0 ? config_.id : "deskbar-" + config_.id;
    if (mdns_query_ptr("_deskbar", "_tcp", 2000, 8, &results) == ESP_OK)
        for (auto* r = results; r && !text[0]; r = r->next)
            if (r->instance_name && name == r->instance_name)
                for (auto* a = r->addr; a && !text[0]; a = a->next)
                    if (a->addr.type == ESP_IPADDR_TYPE_V4) esp_ip4addr_ntoa(&a->addr.u_addr.ip4, text, sizeof text);
    mdns_query_results_free(results);
    return text;
}

void Net::run() {
    bring_up();
    for (int attempt = 0;; ++attempt) {
#if CONFIG_DESKBAR_NETWORK_WIFI
        if (!up_ && attempt > 0) esp_wifi_connect();
#endif
        if (up_ && session()) attempt = -1;
        const auto until = now_ms() + deskbar::backoff_ms(attempt < 0 ? 0 : attempt, esp_random());
        hurry_ = false;
        while (now_ms() < until && !hurry_) vTaskDelay(pdMS_TO_TICKS(50));
    }
}

bool Net::session() {
    const auto host = resolve();
    if (host.empty()) { say("Mac not found on this network"); return false; }
    const psk_hint_key_t key{reinterpret_cast<const uint8_t*>(config_.key.data()), config_.key.size(), config_.id.c_str()};
    auto* tls = esp_transport_ssl_init();
    esp_transport_ssl_set_psk_key_hint(tls, &key);
    auto* ws = esp_transport_ws_init(tls);
    esp_transport_ws_set_path(ws, "/");
    bool answered = false;
    if (esp_transport_connect(ws, host.c_str(), config_.port, 5000) == 0) {
        ESP_LOGI(tag, "Connected");
        { std::lock_guard lock(mutex_); out_.clear(); }
        drop_ = false;
        post({Event::connected, {}});
        std::string message;
        std::vector<char> chunk(4096);
        auto heard = now_ms();
        while (up_ && !drop_ && now_ms() - heard < 10000) {
            const int ready = esp_transport_poll_read(ws, 10);
            if (ready < 0) break;
            if (ready > 0) {
                const int n = esp_transport_read(ws, chunk.data(), chunk.size(), 1000);
                if (n < 0) break;
                const auto kind = esp_transport_ws_get_read_opcode(ws);
                if (kind == WS_TRANSPORT_OPCODES_CLOSE) break;
                const bool data = kind == WS_TRANSPORT_OPCODES_TEXT || kind == WS_TRANSPORT_OPCODES_BINARY || kind == WS_TRANSPORT_OPCODES_CONT;
                if (n > 0 && data) {
                    static size_t frame;  // bytes of the current frame read so far
                    if (message.empty()) frame = 0;
                    message.append(chunk.data(), n);
                    frame += n;
                    if (message.size() > deskbar::Core::max_frame) break;
                    if (frame >= static_cast<size_t>(esp_transport_ws_get_read_payload_len(ws))) {
                        frame = 0;
                        if (esp_transport_ws_get_fin_flag(ws)) {
                            heard = now_ms();
                            if (!answered) { answered = true; say(""); }
                            post({Event::message, std::move(message)});
                            message.clear();
                        }
                    }
                }
            }
            std::deque<std::string> lines;
            { std::lock_guard lock(mutex_); lines.swap(out_); }
            bool sent = true;
            for (auto& line : lines) {
                const auto opcode = static_cast<ws_transport_opcodes_t>(WS_TRANSPORT_OPCODES_TEXT | WS_TRANSPORT_OPCODES_FIN);
                sent = sent && esp_transport_ws_send_raw(ws, opcode, line.data(), line.size(), 3000) >= 0;
            }
            if (!sent) break;
        }
        ESP_LOGW(tag, "Disconnected");
        post({Event::disconnected, {}});
    }
    if (!answered) say("Mac did not answer");
    esp_transport_close(ws);
    esp_transport_destroy(ws);
    esp_transport_destroy(tls);
    return answered;
}
