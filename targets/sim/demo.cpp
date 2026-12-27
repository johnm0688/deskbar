#include "demo.hpp"

#include <json.hpp>

using nlohmann::json;
using deskbar::Mode;
using deskbar::View;

namespace {
json session(const std::string& provider, const std::string& project, const std::string& state, const std::string& activity,
             const std::string& detail = "", const std::string& tests = "", int elapsed = -1) {
    return {{"id", provider + project}, {"provider", provider}, {"project", project}, {"folder", "~/Dev/" + project}, {"branch", ""},
            {"state", state}, {"activity", activity}, {"detail", detail}, {"tests", tests}, {"elapsed_ms", elapsed}};
}
json approval(const std::string& title = "Run project tests?", const std::string& command = "npm test") {
    auto s = session("claude", "my-app", "awaiting_decision", "Needs approval");
    s["request"] = {{"id", "demo-approval"}, {"kind", "approval"}, {"title", title}, {"body", command},
                    {"folder", "~/Dev/my-app"}, {"can_allow", true}, {"queued", 0}, {"expires_ms", 3600000}};
    return s;
}
json question() {
    auto s = session("claude", "my-app", "awaiting_reply", "Has a question");
    s["request"] = {{"id", "demo-question"}, {"kind", "question"}, {"title", "Which tests should I run?"}, {"expires_ms", 3600000},
                    {"options", {"Unit tests only", "Full test suite"}}};
    return s;
}
json codex() {
    auto s = session("codex", "api-server", "working", "Running tests", "xcodebuild test", "running", 136000);
    s["branch"] = "feat/search-filters";
    return s;
}
json running() { return session("claude", "my-app", "working", "Running tests", "npm test", "running", 18000); }
json passed() { return session("claude", "my-app", "finished", "Tests passed", "", "passed"); }
json denied() { return session("claude", "my-app", "denied", "Request denied"); }

std::string snapshot(const std::vector<json>& sessions, bool locked = false) {
    json activity = json::array();
    if (!sessions.empty())
        for (auto [time, provider, project, text] : {std::tuple{"14:12", "claude", "my-app", "Requested approval"},
                                                     {"14:09", "codex", "api-server", "Tests failed"}, {"14:02", "claude", "my-app", "Tests passed"},
                                                     {"13:58", "claude", "my-app", "Session started"}, {"13:40", "codex", "api-server", "Turn finished"}})
            activity.push_back({{"time", time}, {"provider", provider}, {"project", project}, {"text", text}});
    return json{{"v", 1}, {"type", "snapshot"}, {"locked", locked}, {"total", sessions.size()}, {"sessions", sessions}, {"activity", activity}}.dump();
}
std::string reply(const char* type, json fields) {
    fields["v"] = 1;
    fields["type"] = type;
    return fields.dump();
}
json widget(const char* id, const char* kind, const char* icon, const char* color, const std::string& title, const std::string& value,
            const std::string& detail) {
    return {{"widget", id}, {"kind", kind}, {"icon", icon}, {"color", color}, {"title", title}, {"value", value}, {"detail", detail},
            {"status", "live"}};
}
json act(const char* id, const std::string& label, const char* style = "normal", const char* confirm = "") {
    return {{"id", id}, {"label", label}, {"style", style}, {"confirm", confirm}};
}
std::string artwork() {
    static const char* digits = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    constexpr int n = 48;
    std::vector<uint8_t> raw;
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x) {
            const int d = (x * x + (n - y) * (n - y)) / 90 % 3;
            const uint16_t c = d == 0 ? 0x5E57 : d == 1 ? 0x2BF0 : 0x1186;
            raw.push_back(static_cast<uint8_t>(c));
            raw.push_back(static_cast<uint8_t>(c >> 8));
        }
    std::string out;
    for (size_t i = 0; i < raw.size(); i += 3) {
        const uint32_t v = static_cast<uint32_t>(raw[i]) << 16 | static_cast<uint32_t>(raw[i + 1]) << 8 | raw[i + 2];
        for (int s = 18; s >= 0; s -= 6) out += digits[v >> s & 63];
    }
    return reply("art", {{"widget", "music"}, {"width", n}, {"height", n}, {"data", out}});
}
}  // namespace

const char* Demo::name(int n) {
    static const char* names[] = {"overview", "request", "running", "result", "denied", "codex-session", "question", "reply", "failed",
                                  "activity", "day", "tasks", "focus", "call", "call-task", "music", "home", "ambient", "controls", "offline",
                                  "setup", "pairing", "updating", "recovery", "locked", "confirm", "many-sessions", "long-command",
                                  "no-sessions", "device", "options", "long-names", "light-theme"};
    return n >= 1 && n <= count ? names[n - 1] : "";
}

std::vector<std::string> Demo::widgets() const {
    std::vector<std::string> out;
    auto add = [&](json w) { out.push_back(reply("widget", std::move(w))); };
    auto calendar = widget("calendar", "event", "calendar", "purple", "In 18 minutes", "Sprint review", "14:30 – 15:00");
    calendar["items"] = {{{"id", "1"}, {"text", "14:30  Sprint review"}}, {{"id", "2"}, {"text", "16:00  Design catch-up"}}};
    calendar["actions"] = {act("join", "Join on Mac", "primary")};
    add(calendar);
    const char* names[] = {"Review team roles", "Check the iOS build", "Plan the sprint"};
    auto tasks = widget("tasks", "list", "tasks", "green", "Tasks", "", "Today");
    int done = 0;
    for (int i = 0; i < 3; ++i) { done += done_[i]; tasks["items"].push_back({{"id", std::to_string(i)}, {"text", names[i]}, {"done", done_[i]}}); }
    tasks["value"] = std::to_string(done) + " of 3";
    tasks["progress"] = done / 3.0;
    add(tasks);
    auto music = widget("music", "media", "music", "green", "Office speakers", "Tidal Pool", playing_ ? "01:28 of 03:51" : "Paused");
    music["progress"] = 0.38;
    music["keep_art"] = true;
    music["actions"] = {act("previous", "Previous"), act("toggle", playing_ ? "Pause" : "Play", "primary"), act("next", "Next"), act("open", "Open Music")};
    add(music);
    add(widget("weather", "metric", "weather", "blue", "Cornwall", "12°", "Partly cloudy"));
    auto lamp = widget("home", "toggle", "light", lamp_ ? "orange" : "", "Desk lamp", lamp_ ? "On" : "Off", "Office");
    lamp["actions"] = {act("toggle", lamp_ ? "Turn off" : "Turn on", "primary")};
    add(lamp);
    auto climate = widget("climate", "stepper", "climate", "green", "Office", std::to_string(target_) + "°C", "Now 21.4°C");
    climate["actions"] = {act("down", "Cooler", "minus"), act("up", "Warmer", "plus")};
    add(climate);
    auto call = widget("call", "event", "call", "purple", "Sprint review", "08:24", "Transcription is off");
    call["actions"] = {act("mute", muted_ ? "Unmute" : "Mute", muted_ ? "primary" : "normal"), act("camera", "Camera"), act("note", "Add task"),
                       act("leave", "Leave", "danger", "Leave the call?")};
    add(call);
    auto task = widget("call-task", "text", "tasks", "purple", "From sprint review", "Check the iOS build", "Adds to today's tasks");
    task["actions"] = {act("add", "Add to today", "primary"), act("edit", "Edit on Mac")};
    add(task);
    return out;
}

std::vector<std::string> Demo::show(int n, deskbar::Core& core, deskbar::Ui& ui, int64_t now) {
    offline_ = n == 20;
    next_ = -1;
    core.dismiss_reply();
    core.action = {};
    core.device.mode = Mode::normal;
    core.device.code = "";
    core.settings = {};
    core.settings.idle_minutes = 0;
    core.settings.night_from = core.settings.night_to = 0;
    core.focus = {};
    core.layout = {1, {{"Sessions", {{"sessions", 2}, {"clock", 1}}},
                       {"Day", {{"calendar", 1}, {"tasks", 1}, {"focus", 1}, {"music", 1}}},
                       {"Home", {{"weather", 1}, {"home", 1}, {"climate", 1}, {"controls", 1}}}}};
    std::vector<json> list{approval(), codex()};
    View view = View::session;
    std::string subject = "claudemy-app";
    int page = -1;
    bool locked = false;
    switch (n) {
        case 1: page = 0; break;
        case 3: list[0] = running(); break;
        case 4: list[0] = passed(); break;
        case 5: list[0] = denied(); break;
        case 6: subject = "codexapi-server"; break;
        case 7: case 8: list[0] = question(); break;
        case 9: list[1] = session("codex", "api-server", "failed", "Tests failed", "", "failed"); subject = "codexapi-server"; break;
        case 10: view = View::activity; break;
        case 11: page = 1; break;
        case 12: view = View::widget; subject = "tasks"; break;
        case 13: view = View::focus; break;
        case 14: view = View::widget; subject = "call"; break;
        case 15: view = View::widget; subject = "call-task"; break;
        case 16: view = View::widget; subject = "music"; break;
        case 17: page = 2; break;
        case 18: view = View::ambient; break;
        case 19: view = View::controls; break;
        case 20: core.disconnected(now); break;
        case 21: core.device.mode = Mode::setup; break;
        case 22: core.device.mode = Mode::pairing; core.device.code = "482 913"; break;
        case 23: core.device.mode = Mode::updating; core.device.progress = 64; break;
        case 24: core.device.mode = Mode::recovery; break;
        case 25: locked = true; break;
        case 26: view = View::widget; subject = "call"; break;
        case 27:
            view = View::sessions;
            for (int i = 1; i < 9; ++i) list.push_back(session(i % 2 ? "claude" : "codex", "Project " + std::to_string(i), "working", "Editing files", "", "", 1000 * i));
            break;
        case 28: list[0] = approval("Run this command?", "npm run build --workspace=packages/web -- --mode production --sourcemap --report out.json"); break;
        case 29: list.clear(); page = 0; break;
        case 30: view = View::device; break;
        case 31: view = View::options; break;
        case 32:
            list[0] = session("claude", "customer-notifications-service-préproduction", "working", "Editing files", "NotificationPreferencesViewController.swift", "", 7500000);
            page = 0;
            break;
        case 33: core.settings.light = true; page = 0; break;
        default: break;
    }
    ui.invalidate();
    std::vector<std::string> out = widgets();
    out.push_back(artwork());
    if (!offline_) out.push_back(snapshot(list, locked));
    for (auto& line : out) core.receive(line, now);
    core.outbox.clear();
    if (page >= 0) {
        ui.open_page(0);
        // Each configured page may cover several screens on small panels.
        ui.open_page(page == 0 ? 0 : page == 1 ? (ui.page_count() <= 3 ? 1 : ui.page_count() * 1 / 3) : (ui.page_count() <= 3 ? 2 : ui.page_count() * 2 / 3));
    } else {
        ui.open(view, subject);
    }
    if (n == 8)  // Held on screen for review. Live replies clear after a moment.
        core.reply = {deskbar::ReplyStatus::sent, subject, "demo-question", "option:0", "Unit tests only", {}, now + 86400000};
    return {};
}

std::vector<std::string> Demo::handle(const std::string& line, int64_t now) {
    auto j = json::parse(line, nullptr, false);
    if (!j.is_object()) return {};
    const auto type = j.value("type", "");
    if (type == "decision") {
        const auto choice = j.value("choice", "");
        json next = running();
        if (choice == "deny") next = denied();
        else if (choice == "mac") next = session("claude", "my-app", "awaiting_mac", "Review on the Mac");
        else next_ = now + 7000;
        return {reply("receipt", {{"request", j.value("request", "")}, {"accepted", true}, {"reason", ""}}), snapshot({next, codex()})};
    }
    if (type == "history_clear") return {snapshot({})};
    if (type != "action") return {};
    const auto widget = j.value("widget", ""), action = j.value("action", ""), item = j.value("item", "");
    if (widget == "home") lamp_ = !lamp_;
    if (widget == "climate") target_ += action == "up" ? 1 : -1;
    if (widget == "music" && action == "toggle") playing_ = !playing_;
    if (widget == "call" && action == "mute") muted_ = !muted_;
    if (widget == "tasks" && item.size() == 1 && item[0] >= '0' && item[0] <= '2') done_[item[0] - '0'] ^= true;
    auto out = widgets();
    out.push_back(reply("result", {{"ref", j.value("ref", 0)}, {"ok", true}, {"reason", ""}}));
    return out;
}

std::vector<std::string> Demo::tick(int64_t now) {
    std::vector<std::string> out;
    if (offline_) return out;
    if (now - ping_ > 1000) { ping_ = now; out.push_back(R"({"v":1,"type":"ping"})"); }
    if (next_ >= 0 && now >= next_) { next_ = -1; out.push_back(snapshot({passed(), codex()})); }
    return out;
}
