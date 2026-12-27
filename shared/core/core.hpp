// Display state and protocol, independent of LVGL and of the operating system.
#pragma once
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace deskbar {

// Times count from when the device started, so something older than that is negative.
constexpr int64_t never = -(1LL << 50);

struct Request {
    std::string id, kind, title, body, folder, reason;
    std::vector<std::string> options;
    bool can_allow = false;
    int queued = 0;
    int64_t expires_at = 0;
};

struct Session {
    std::string id, provider, project, folder, branch, state, activity, detail, tests;
    int64_t started_at = never;
    std::optional<Request> request;
};

struct Activity {
    std::string time, project, provider, text;
};

enum class ReplyStatus { none, sending, sent, refused, unconfirmed };

struct Reply {
    ReplyStatus status = ReplyStatus::none;
    std::string session, request, choice, label, reason;
    int64_t since = 0;
};

// Every provider is drawn with these generic parts, so new ones need no firmware change.
struct WidgetItem { std::string id, text; bool done = false; };
struct WidgetAction { std::string id, label, style, confirm; };
struct Widget {
    std::string id, kind, title, icon, color, value, detail;
    std::string status;     // live, sample, unavailable or stale
    double progress = -1;   // 0 to 1, or negative for none
    std::vector<WidgetItem> items;
    std::vector<WidgetAction> actions;
    int art_w = 0, art_h = 0;
    std::vector<uint8_t> art;  // RGB565, little endian
};

struct Tile { std::string widget; int span = 1; };
struct Page { std::string name; std::vector<Tile> tiles; };
struct Layout {
    int revision = 0;
    std::vector<Page> pages;
    static Layout standard();
};

struct Settings {
    int brightness = 100, night_brightness = 30;
    int night_from = 22 * 60, night_to = 7 * 60;  // minutes after midnight, equal means never
    int idle_minutes = 10;                        // 0 means never dim
    int quiet_from = 0, quiet_to = 0;
    bool alerts = true, light = false, clock24 = true;
    static bool within(int minute, int from, int to);
};

struct Focus {
    static constexpr int64_t standard = 25 * 60 * 1000;
    int64_t length = standard, remaining = standard, started_at = -1, changed_at = never;
    int64_t left(int64_t now) const;
};

struct ActionState { std::string widget, action, message; bool waiting = false; int64_t since = 0; };

// Device condition, set by the platform.
enum class Mode { normal, setup, pairing, updating, recovery };
struct Device {
    std::string id = "simulator", name = "Deskbar simulator", board = "simulator", firmware = "dev", network, address, note;
    Mode mode = Mode::normal;
    std::string code;        // six digits while pairing
    int progress = 0;        // percent while updating
    int64_t free_memory = -1;
    bool low_memory = false;
    int width = 0, height = 0, dpi = 0;
};

class Core {
public:
    static constexpr int64_t stale_ms = 3500;     // The companion pings every second.
    static constexpr int64_t receipt_ms = 1500;
    static constexpr int64_t action_ms = 5000;
    static constexpr size_t max_frame = 16 * 1024;
    static constexpr size_t max_widgets = 32;

    std::function<void(const std::string& key, const std::string& value)> save;  // optional persistence
    std::function<void(int64_t epoch_ms, int offset_s)> set_time;
    std::function<int64_t()> wall_ms;
    std::function<void(const std::string& type, const std::string& line)> on_update;  // firmware transfer

    // Times are monotonic milliseconds supplied by the caller.
    void connected();                                    // queues hello
    std::optional<std::string> show;  // The Mac suggests this widget. Empty: back to the first page.
    bool changed = false;  // Set by messages that alter what is shown, so pings do not redraw it.
    bool receive(const std::string& line, int64_t now);  // false: protocol error, disconnect
    void disconnected(int64_t now);
    bool tick(int64_t now);                              // true: something visible changed
    void restore(const std::string& key, const std::string& value);

    bool choose(const std::string& session, const std::string& request, const std::string& choice,
                const std::string& label, int64_t now);
    bool act(const std::string& widget, const std::string& action, const std::string& item, int64_t now);
    enum class FocusAction { start, pause, reset };
    void focus_action(FocusAction action, int64_t now);
    void open_mac(const std::string& session);
    void clear_history();
    void send_raw(const std::string& type, const std::string& fields_json);
    void change_settings(const Settings& next);
    void dismiss_reply() { reply = {}; }

    const Session* find(const std::string& id) const;
    const Widget* widget(const std::string& id) const;
    int waiting() const;  // sessions with an open request
    bool is_live(int64_t now) const { return online && now - last_seen_ <= stale_ms; }

    std::vector<std::string> outbox;  // complete lines for the platform to send
    Device device;
    bool online = false, ever_online = false, locked = false;
    int total = 0;
    int64_t last_sync = -1;
    std::vector<Session> sessions;
    std::vector<Activity> activity;
    std::map<std::string, Widget> widgets;
    Layout layout = Layout::standard();
    Settings settings;
    Focus focus;
    Reply reply;
    ActionState action;

private:
    void emit_focus(int64_t now);
    bool lapsed_ = false;  // the Mac went quiet but the link stayed open
    int64_t last_seen_ = 0, in_seq_ = 0, out_seq_ = 0, ref_ = 0, status_at_ = -2000;
    bool resync_ = false;
};

}  // namespace deskbar
