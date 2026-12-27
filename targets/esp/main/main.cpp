// Deskbar firmware: the interface task owns the screen, the touch panel and all display state.
#include <sys/time.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <utility>

#include "board.hpp"
#include "core.hpp"
#include "driver/uart.h"
#include "esp_app_desc.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_ota_ops.h"
#include "esp_random.h"
#include "esp_system.h"
#include "esp_task_wdt.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "net.hpp"
#include "pairing.hpp"
#include "panel.hpp"
#include "store.hpp"
#include "ui.hpp"
#include "update.hpp"
#if CONFIG_USJ_ENABLE_USB_SERIAL_JTAG
#include "driver/usb_serial_jtag.h"
#endif
#if SOC_MIPI_DSI_SUPPORTED
#include "esp_lcd_mipi_dsi.h"
#endif

using namespace deskbar;
static const char* tag = "deskbar";
static_assert(CONFIG_DESKBAR_ROTATION % 90 == 0 && CONFIG_DESKBAR_ROTATION >= 0 && CONFIG_DESKBAR_ROTATION < 360, "Rotation must be 0, 90, 180 or 270");

#define FONT(name) extern const uint8_t name##_start[] asm("_binary_" #name "_ttf_start"), name##_end[] asm("_binary_" #name "_ttf_end")
FONT(text); FONT(label); FONT(title); FONT(mono); FONT(icons);
#undef FONT

static Board board;
static Rotation rotation;
static uint16_t* turned = nullptr;

static int64_t now_ms() { return esp_timer_get_time() / 1000; }

// Pairing uses whichever serial connection the board's USB socket has.
static void serial_start() {
    uart_driver_install(UART_NUM_0, 4096, 0, 0, nullptr, 0);
#if CONFIG_USJ_ENABLE_USB_SERIAL_JTAG
    usb_serial_jtag_driver_config_t config = USB_SERIAL_JTAG_DRIVER_CONFIG_DEFAULT();
    config.rx_buffer_size = 4096;
    config.tx_buffer_size = 1024;
    usb_serial_jtag_driver_install(&config);
#endif
}
static int serial_read(char* data, int size) {
    int n = uart_read_bytes(UART_NUM_0, data, size, 0);
#if CONFIG_USJ_ENABLE_USB_SERIAL_JTAG
    if (n <= 0) n = usb_serial_jtag_read_bytes(data, size, 0);
#endif
    return n;
}
static void serial_write(const std::string& text) {
    const auto line = "\n" + text;  // Starts clear of any log output.
    uart_write_bytes(UART_NUM_0, line.data(), line.size());
#if CONFIG_USJ_ENABLE_USB_SERIAL_JTAG
    if (usb_serial_jtag_is_connected()) usb_serial_jtag_write_bytes(line.data(), line.size(), pdMS_TO_TICKS(50));
#endif
}

static uint16_t* draw_buffer(size_t bytes) {
    void* p = heap_caps_aligned_alloc(128, bytes, MALLOC_CAP_INTERNAL | MALLOC_CAP_DMA);
    if (!p) p = heap_caps_aligned_alloc(128, bytes, MALLOC_CAP_SPIRAM);
    return static_cast<uint16_t*>(p);
}

static void flush(lv_display_t* display, const lv_area_t* area, uint8_t* pixels) {
    const int w = lv_area_get_width(area), h = lv_area_get_height(area);
    auto* data = reinterpret_cast<uint16_t*>(pixels);
    if (rotation.degrees) { rotation.turn(data, turned, w, h); data = turned; }
    const auto a = rotation.to_panel(area->x1, area->y1), b = rotation.to_panel(area->x2, area->y2);
    esp_lcd_panel_draw_bitmap(board.panel, std::min(a.x, b.x), std::min(a.y, b.y), std::max(a.x, b.x) + 1, std::max(a.y, b.y) + 1, data);
    if (board.flush == Board::Flush::immediate) lv_display_flush_ready(display);
}

static bool screen_start() {
    if (!board_start(board)) return false;
    rotation = {CONFIG_DESKBAR_ROTATION, board.width, board.height};
    lv_init();
    lv_tick_set_cb([]() -> uint32_t { return static_cast<uint32_t>(now_ms()); });
    auto* display = lv_display_create(rotation.ui_width(), rotation.ui_height());
    lv_display_set_color_format(display, LV_COLOR_FORMAT_RGB565);
    const size_t bytes = (rotation.ui_width() * std::max(rotation.ui_height() / 12, 32) * 2 + 127) & ~127u;
    auto* buffer = draw_buffer(bytes);
    if (rotation.degrees) turned = draw_buffer(bytes);
    if (!buffer || (rotation.degrees && !turned)) return false;
    lv_display_set_buffers(display, buffer, nullptr, bytes, LV_DISPLAY_RENDER_MODE_PARTIAL);
    lv_display_set_flush_cb(display, flush);
#if SOC_MIPI_DSI_SUPPORTED
    if (board.flush == Board::Flush::dsi) {
        esp_lcd_dpi_panel_event_callbacks_t events = {};
        events.on_color_trans_done = [](esp_lcd_panel_handle_t, esp_lcd_dpi_panel_event_data_t*, void* d) IRAM_ATTR {
            lv_display_flush_ready(static_cast<lv_display_t*>(d));
            return false;
        };
        if (esp_lcd_dpi_panel_register_event_callbacks(board.panel, &events, display) != ESP_OK) return false;
    }
#endif
    auto* touch = lv_indev_create();
    lv_indev_set_type(touch, LV_INDEV_TYPE_POINTER);
    lv_indev_set_read_cb(touch, [](lv_indev_t*, lv_indev_data_t* data) {
        static lv_point_t last{0, 0};
        int x = 0, y = 0;
        const bool down = board.touch && board.touch(x, y);
        if (down) {
            const auto p = rotation.to_ui(x, y);
            last = {std::clamp(p.x, 0, rotation.ui_width() - 1), std::clamp(p.y, 0, rotation.ui_height() - 1)};
        }
        data->point = last;
        data->state = down ? LV_INDEV_STATE_PRESSED : LV_INDEV_STATE_RELEASED;
    });
    return true;
}

static std::string random_hex() {
    char out[33];
    for (int i = 0; i < 4; ++i) std::snprintf(out + i * 8, 9, "%08lx", static_cast<unsigned long>(esp_random()));
    return out;
}
static std::string unhex(const std::string& s) {
    std::string out;
    for (size_t i = 0; i + 1 < s.size(); i += 2) out += static_cast<char>(std::strtol(s.substr(i, 2).c_str(), nullptr, 16));
    return out;
}

static void interface(void*) {
    static Core core;
    static Net net;
    static Update update(core);
    const bool intact = store::start();
    const auto* app = esp_app_get_description();
    uint8_t mac[6] = {};
    esp_efuse_mac_get_default(mac);
    char id[24];
    std::snprintf(id, sizeof id, "deskbar-%02x%02x%02x%02x%02x%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    const bool shown = screen_start();

    // A new version must show it can drive this hardware, or the previous one returns.
    esp_ota_img_states_t state = ESP_OTA_IMG_UNDEFINED;
    esp_ota_get_state_partition(esp_ota_get_running_partition(), &state);
    const bool stored = store::works(), healthy = shown && board.touch && stored;
    ESP_LOGI(tag, "%s %s: screen %s, touch %s, storage %s", app->project_name, app->version, shown ? "ok" : "FAILED",
             board.touch ? "ok" : "FAILED", stored ? "ok" : "FAILED");
    if (state == ESP_OTA_IMG_PENDING_VERIFY && !healthy) esp_ota_mark_app_invalid_rollback_and_reboot();
    if (!shown) {  // Nothing can be displayed, so say so on the serial port and try again.
        vTaskDelay(pdMS_TO_TICKS(10000));
        esp_restart();
    }

    auto& d = core.device;
    d.id = id;
    d.name = "Deskbar";
    d.board = std::string(app->project_name).substr(sizeof "deskbar-" - 1);
    d.firmware = app->version;
    d.width = rotation.ui_width();
    d.height = rotation.ui_height();
    d.dpi = CONFIG_DESKBAR_DPI;
    if (!board.touch) { d.mode = Mode::recovery; d.note = "The touch panel is not responding. Turn the display off and on."; }
    else if (!stored) { d.mode = Mode::recovery; d.note = "Storage is not working. Reinstall the firmware by USB."; }

    core.wall_ms = [] { timeval t; gettimeofday(&t, nullptr); return static_cast<int64_t>(t.tv_sec) * 1000 + t.tv_usec / 1000; };
    core.set_time = [](int64_t epoch_ms, int offset) {
        const timeval t{static_cast<time_t>(epoch_ms / 1000), static_cast<suseconds_t>(epoch_ms % 1000 * 1000)};
        settimeofday(&t, nullptr);
        char zone[24];  // POSIX zones count west of Greenwich.
        std::snprintf(zone, sizeof zone, "<L>%c%d:%02d:%02d", offset > 0 ? '-' : '+', std::abs(offset) / 3600, std::abs(offset) / 60 % 60, std::abs(offset) % 60);
        setenv("TZ", zone, 1);
        tzset();
    };
    for (const char* key : {"layout", "settings", "focus"}) core.restore(key, store::get(key));
    core.save = [](const std::string& key, const std::string& value) { store::set(key.c_str(), value); };
    core.on_update = [](const std::string& type, const std::string& line) { update.receive(type, line); };

    int64_t restart_at = 0;
    Pairing pairing(core, random_hex, serial_write, [&](const Provision& p) {
        const bool ok = store::set("ssid", p.ssid) && store::set("password", p.password) && store::set("host", p.host) &&
                        store::set("port", std::to_string(p.port)) && store::set("key", unhex(p.key));
        if (ok) restart_at = now_ms() + 1000;  // Starts again on the new network.
        return ok;
    });

    Platform os;
    os.now = now_ms;
    os.time = [](const char* format) -> std::string {
        const time_t t = std::time(nullptr);
        if (t < 1700000000) return "--:--";  // The Mac has not set the clock yet.
        std::tm local = {};
        localtime_r(&t, &local);
        char out[64];
        return std::string(out, std::strftime(out, sizeof out, format, &local));
    };
    os.retry = [] { net.retry(); };
    if (board.brightness) os.backlight = [](int percent) { board.brightness(percent); };
    os.factory_reset = [] { store::erase_all(); esp_restart(); };
    os.confirm_pairing = [&](bool yes) { pairing.confirm(yes); };

    auto data = [](const uint8_t* from, const uint8_t* to) { return FontData{from, static_cast<size_t>(to - from)}; };
    const FontSet fonts{data(text_start, text_end), data(label_start, label_end), data(title_start, title_end), data(mono_start, mono_end),
                        data(icons_start, icons_end)};
    static Ui* ui;
    ui = new Ui(core, os, fonts, d.width, d.height, d.dpi, false);

    Net::Config config{id, store::get("ssid"), store::get("password"), store::get("host"), store::get("key"), std::atoi(store::get("port").c_str())};
    d.network = config.ssid;
    if (config.key.size() == 32 && config.port > 0) {
        net.start(config);
    } else if (d.mode == Mode::normal) {
        d.mode = Mode::setup;
        if (!intact) d.note = "Storage was damaged and has been cleared. Pair this display again.";
    }

    serial_start();
    esp_task_wdt_add(nullptr);
    std::string line;
    int64_t measured = -1000, confirmed = 0;
    for (;;) {
        esp_task_wdt_reset();
        const auto now = now_ms();
        for (auto& e : net.take()) {
            if (e.kind != Event::message) ui->invalidate();
            if (e.kind == Event::connected) core.connected();
            else if (e.kind == Event::message) { if (!core.receive(e.text, now)) net.drop(); }
            else { core.disconnected(now); if (!update.restart) update.cancel(); }
        }
        if (std::exchange(core.changed, false)) ui->invalidate();
        char bytes[256];
        for (int n; (n = serial_read(bytes, sizeof bytes)) > 0;) {
            if (pairing.receive(bytes, n)) ui->invalidate();
            if (board.serial) for (int i = 0; i < n; ++i) {
                if (bytes[i] == '\n') { board.serial(line); line.clear(); }
                else if (line.size() < 100) line += bytes[i];
            }
        }
        if (now - measured >= 1000) {
            measured = now;
            d.free_memory = heap_caps_get_free_size(MALLOC_CAP_DEFAULT);
            d.low_memory = d.free_memory < 256 * 1024 || heap_caps_get_free_size(MALLOC_CAP_INTERNAL) < 12 * 1024;
            d.address = net.address();
            if (const auto note = net.note(); d.mode != Mode::recovery && d.mode != Mode::setup && note != d.note) { d.note = note; ui->invalidate(); }
        }
        if (update.restart && !restart_at) restart_at = now + 1000;
        if (restart_at && now > restart_at) esp_restart();
        ui->update();
        const uint32_t idle = lv_timer_handler();
        if (state == ESP_OTA_IMG_PENDING_VERIFY && !confirmed && now > 5000) {  // It has drawn and run for a while.
            confirmed = now;
            esp_ota_mark_app_valid_cancel_rollback();
            ESP_LOGI(tag, "New version kept");
        }
        if (!core.outbox.empty()) net.send(std::exchange(core.outbox, {}));
        vTaskDelay(pdMS_TO_TICKS(std::clamp<uint32_t>(idle, 2, 10)));
    }
}

extern "C" void app_main() {
    // Internal memory: this task also writes to flash, when external memory cannot be read.
    xTaskCreate(interface, "interface", 40 * 1024, nullptr, 4, nullptr);
}
