#include "core.hpp"

#include <utility>

#include <algorithm>
#include <cstdlib>
#include <json.hpp>

namespace deskbar {
using nlohmann::json;

namespace {
// Tolerant readers: wrong types become defaults, never exceptions (firmware builds without them).
std::string text(const json& j, const char* key, size_t limit = 600) {
    auto it = j.find(key);
    if (it == j.end() || !it->is_string()) return {};
    const auto& s = it->get_ref<const std::string&>();
    return s.size() <= limit ? s : std::string{};
}
int64_t number(const json& j, const char* key, int64_t fallback, int64_t low = INT64_MIN, int64_t high = INT64_MAX) {
    auto it = j.find(key);
    if (it == j.end() || !it->is_number_integer()) return fallback;
    return std::clamp(it->get<int64_t>(), low, high);
}
bool flag(const json& j, const char* key, bool fallback = false) {
    auto it = j.find(key);
    return it != j.end() && it->is_boolean() ? it->get<bool>() : fallback;
}
const json& list(const json& j, const char* key) {
    static const json empty = json::array();
    auto it = j.find(key);
    return it != j.end() && it->is_array() ? *it : empty;
}

std::vector<uint8_t> base64(const std::string& in) {
    std::vector<uint8_t> out;
    out.reserve(in.size() * 3 / 4);
    uint32_t acc = 0;
    int bits = 0;
    for (char c : in) {
        int v = c >= 'A' && c <= 'Z' ? c - 'A' : c >= 'a' && c <= 'z' ? c - 'a' + 26 : c >= '0' && c <= '9' ? c - '0' + 52
              : c == '+' ? 62 : c == '/' ? 63 : -1;
        if (c == '=') break;
        if (v < 0) return {};
        acc = acc << 6 | static_cast<uint32_t>(v);
        if ((bits += 6) >= 8) out.push_back(static_cast<uint8_t>(acc >> (bits -= 8)));
    }
    return out;
}

// Returns an empty reason when valid.
std::string parse_layout(const json& j, Layout& out) {
    out.revision = static_cast<int>(number(j, "revision", -1, -1, INT32_MAX));
    if (out.revision < 0) return "Missing revision";
    const auto& pages = list(j, "pages");
    if (pages.empty() || pages.size() > 8) return "Needs 1 to 8 pages";
    for (const auto& p : pages) {
        if (!p.is_object()) return "Invalid page";
        Page page{text(p, "name", 40), {}};
        const auto& tiles = list(p, "tiles");
        if (tiles.empty() || tiles.size() > 12) return "Each page needs 1 to 12 tiles";
        for (const auto& t : tiles) {
            if (!t.is_object()) return "Invalid tile";
            Tile tile{text(t, "widget", 64), static_cast<int>(number(t, "span", 1))};
            if (tile.widget.empty()) return "Tile has no source";
            if (tile.span < 1 || tile.span > 3) return "Tile span must be 1 to 3";
            page.tiles.push_back(std::move(tile));
        }
        out.pages.push_back(std::move(page));
    }
    return {};
}

void parse_settings(const json& j, Settings& s) {
    s.brightness = static_cast<int>(number(j, "brightness", s.brightness, 10, 100));
    s.night_brightness = static_cast<int>(number(j, "night_brightness", s.night_brightness, 5, 100));
    s.night_from = static_cast<int>(number(j, "night_from", s.night_from, 0, 1439));
    s.night_to = static_cast<int>(number(j, "night_to", s.night_to, 0, 1439));
    s.quiet_from = static_cast<int>(number(j, "quiet_from", s.quiet_from, 0, 1439));
    s.quiet_to = static_cast<int>(number(j, "quiet_to", s.quiet_to, 0, 1439));
    s.idle_minutes = static_cast<int>(number(j, "idle_minutes", s.idle_minutes, 0, 240));
    s.alerts = flag(j, "alerts", s.alerts);
    s.light = flag(j, "light", s.light);
    s.clock24 = flag(j, "clock24", s.clock24);
}
json settings_json(const Settings& s) {
    return {{"brightness", s.brightness}, {"night_brightness", s.night_brightness}, {"night_from", s.night_from},
            {"night_to", s.night_to}, {"quiet_from", s.quiet_from}, {"quiet_to", s.quiet_to},
            {"idle_minutes", s.idle_minutes}, {"alerts", s.alerts}, {"light", s.light}, {"clock24", s.clock24}};
}
}  // namespace

Layout Layout::standard() {
    return {0, {{"Sessions", {{"sessions", 2}, {"clock", 1}}},
                {"Day", {{"calendar", 1}, {"tasks", 1}, {"focus", 1}, {"music", 1}}},
                {"Home", {{"weather", 1}, {"home", 1}, {"clock", 1}, {"controls", 1}}}}};
}

bool Settings::within(int minute, int from, int to) {
    if (minute < 0) return false;  // The time is not known yet.
    if (from == to) return false;
    return from < to ? minute >= from && minute < to : minute >= from || minute < to;
}

int64_t Focus::left(int64_t now) const {
    return started_at < 0 ? remaining : std::max<int64_t>(0, remaining - (now - started_at));
}

void Core::send_raw(const std::string& type, const std::string& fields_json) {
    json j = json::parse(fields_json, nullptr, false);
    if (!j.is_object()) j = json::object();
    ++out_seq_;
    j["v"] = 1;
    j["src"] = "display";
    j["dev"] = device.id;
    j["seq"] = out_seq_;
    j["id"] = device.id + "-" + std::to_string(out_seq_);
    j["ts"] = wall_ms ? wall_ms() : 0;
    j["type"] = type;
    outbox.push_back(j.dump(-1, ' ', false, json::error_handler_t::replace) + "\n");
}

void Core::connected() {
    lapsed_ = false;
    outbox.clear();
    in_seq_ = out_seq_ = 0;
    resync_ = false;
    send_raw("hello", json{{"name", device.name}, {"board", device.board}, {"firmware", device.firmware},
                           {"width", device.width}, {"height", device.height}, {"dpi", device.dpi},
                           {"max_frame", max_frame}, {"layout_revision", layout.revision},
                           {"kinds", {"metric", "list", "event", "media", "toggle", "stepper", "text"}}}.dump());
}

bool Core::receive(const std::string& line, int64_t now) {
    if (line.size() > max_frame) return false;
    json j = json::parse(line, nullptr, false);
    if (!j.is_object() || number(j, "v", 0) != 1) return false;
    last_seen_ = now;
    const auto type = text(j, "type");
    if (const auto seq = number(j, "seq", -1); seq >= 0) {
        if (seq <= in_seq_) return true;  // duplicate
        if (seq != in_seq_ + 1 && in_seq_ != 0 && !resync_) {
            // Something was missed. Block controls until a complete state arrives.
            online = false;
            resync_ = changed = true;
            send_raw("resync", "{}");
        }
        in_seq_ = seq;
    }
    if (type != "ping") changed = true;
    if (std::exchange(lapsed_, false) && !resync_ && type != "snapshot") {
        resync_ = true;
        send_raw("resync", "{}");
    }

    if (type == "receipt") {
        if (reply.request == text(j, "request") &&
            (reply.status == ReplyStatus::sending || reply.status == ReplyStatus::unconfirmed)) {
            reply.status = flag(j, "accepted") ? ReplyStatus::sent : ReplyStatus::refused;
            reply.reason = text(j, "reason");
            reply.since = now;
        }
    } else if (type == "result") {
        if (action.waiting && number(j, "ref", -1) == ref_) {
            action.waiting = false;
            action.message = flag(j, "ok") ? "" : text(j, "reason", 120);
            action.since = now;
        }
    } else if (type == "snapshot") {
        std::vector<Session> next;
        for (const auto& s : list(j, "sessions")) {
            if (!s.is_object() || next.size() == 10) continue;
            Session out{text(s, "id"), text(s, "provider"), text(s, "project"), text(s, "folder"), text(s, "branch"),
                        text(s, "state"), text(s, "activity"), text(s, "detail"), text(s, "tests"), -1, {}};
            if (out.id.empty()) continue;
            if (auto ms = number(s, "elapsed_ms", -1); ms >= 0) out.started_at = now - ms;
            if (auto it = s.find("request"); it != s.end() && it->is_object()) {
                const json& r = *it;
                Request q;
                q.id = text(r, "id"); q.kind = text(r, "kind"); q.title = text(r, "title");
                q.body = text(r, "body"); q.folder = text(r, "folder"); q.reason = text(r, "reason");
                q.can_allow = flag(r, "can_allow");
                q.queued = static_cast<int>(number(r, "queued", 0, 0, 999));
                q.expires_at = now + number(r, "expires_ms", 0, 0, 86400000);
                for (const auto& o : list(r, "options"))
                    if (o.is_string() && q.options.size() < 3) q.options.push_back(o.get<std::string>());
                if (!q.id.empty()) out.request = std::move(q);
            }
            next.push_back(std::move(out));
        }
        sessions = std::move(next);
        locked = flag(j, "locked");
        total = static_cast<int>(number(j, "total", static_cast<int64_t>(sessions.size()), 0, 9999));
        activity.clear();
        for (const auto& a : list(j, "activity"))
            if (a.is_object() && activity.size() < 30)
                activity.push_back({text(a, "time"), text(a, "project"), text(a, "provider"), text(a, "text")});
        online = ever_online = true;  // Only a complete snapshot enables controls.
        resync_ = false;
        last_sync = now;
    } else if (type == "widget") {
        Widget w;
        w.id = text(j, "widget", 64); w.kind = text(j, "kind"); w.title = text(j, "title"); w.icon = text(j, "icon");
        w.color = text(j, "color"); w.value = text(j, "value"); w.detail = text(j, "detail"); w.status = text(j, "status");
        if (auto it = j.find("progress"); it != j.end() && it->is_number()) w.progress = std::clamp(it->get<double>(), 0.0, 1.0);
        for (const auto& i : list(j, "items"))
            if (i.is_object() && w.items.size() < 20) w.items.push_back({text(i, "id", 128), text(i, "text", 240), flag(i, "done")});
        for (const auto& a : list(j, "actions"))
            if (a.is_object() && w.actions.size() < 4)
                w.actions.push_back({text(a, "id", 64), text(a, "label", 64), text(a, "style", 16), text(a, "confirm", 200)});
        if (w.id.empty()) return true;
        auto old = widgets.find(w.id);
        if (old == widgets.end() && widgets.size() >= max_widgets) return true;
        if (old != widgets.end() && flag(j, "keep_art")) {
            w.art = std::move(old->second.art); w.art_w = old->second.art_w; w.art_h = old->second.art_h;
        }
        widgets[w.id] = std::move(w);
    } else if (type == "widget_remove") {
        widgets.erase(text(j, "widget", 64));
    } else if (type == "art") {
        auto it = widgets.find(text(j, "widget", 64));
        const auto w = number(j, "width", 0, 0, 128), h = number(j, "height", 0, 0, 128);
        auto data = base64(text(j, "data", max_frame));
        if (it != widgets.end() && w > 0 && h > 0 && data.size() == static_cast<size_t>(w * h * 2)) {
            it->second.art = std::move(data);
            it->second.art_w = static_cast<int>(w);
            it->second.art_h = static_cast<int>(h);
        }
    } else if (type == "show") {
        show = text(j, "widget", 64);
    } else if (type == "layout") {
        Layout next;
        const auto reason = parse_layout(j, next);
        const int revision = next.revision;
        if (reason.empty()) {
            layout = std::move(next);
            if (save) save("layout", line);
        }
        send_raw("layout_ack", json{{"revision", revision}, {"ok", reason.empty()}, {"reason", reason}}.dump());
    } else if (type == "settings") {
        parse_settings(j, settings);
        if (save) save("settings", settings_json(settings).dump());
    } else if (type == "time") {
        if (set_time) set_time(number(j, "epoch_ms", 0), static_cast<int>(number(j, "offset_s", 0, -86400, 86400)));
    } else if (type == "focus") {
        // The most recent change wins, whichever side made it.
        const auto changed = now - number(j, "age_ms", 0, 0, INT32_MAX);
        if (focus.changed_at >= 0 && focus.changed_at > changed) {
            emit_focus(now);
        } else {
            focus.length = number(j, "length_ms", Focus::standard, 1000, 86400000);
            focus.remaining = number(j, "remaining_ms", focus.length, 0, focus.length);
            focus.started_at = flag(j, "running") ? now : -1;
            focus.changed_at = changed;
        }
    } else if (type.rfind("ota_", 0) == 0) {
        if (on_update) on_update(type, line);
    }
    return true;
}

void Core::disconnected(int64_t now) {
    online = false;
    outbox.clear();
    // The decision may or may not have arrived, so never claim either.
    if (reply.status == ReplyStatus::sending) reply.status = ReplyStatus::unconfirmed;
    if (action.waiting) action = {action.widget, action.action, "Not confirmed. Check the Mac.", false, now};
    for (auto& [id, w] : widgets) if (w.status == "live") w.status = "stale";
}

bool Core::tick(int64_t now) {
    bool changed = false;
    if (online && now - status_at_ >= 2000) {  // Tells the Mac this link is alive.
        status_at_ = now;
        send_raw("status", json{{"free_memory", device.free_memory}, {"network", device.network}}.dump());
    }
    if (online && now - last_seen_ > stale_ms) { disconnected(now); lapsed_ = changed = true; }
    if (reply.status == ReplyStatus::sending && now - reply.since > receipt_ms) {
        reply.status = ReplyStatus::unconfirmed;
        changed = true;
    }
    if (reply.status == ReplyStatus::sent && now - reply.since > 2500) { reply = {}; changed = true; }
    if (action.waiting && now - action.since > action_ms) {
        action.waiting = false;
        action.message = "No response. Check the Mac.";
        action.since = now;
        changed = true;
    }
    if (!action.waiting && !action.message.empty() && now - action.since > 4000) { action = {}; changed = true; }
    if (focus.started_at >= 0 && focus.left(now) == 0) {
        focus.remaining = 0;
        focus.started_at = -1;
        focus.changed_at = now;
        changed = true;
    }
    for (auto& s : sessions)
        if (s.request && now >= s.request->expires_at) {
            s.request.reset();
            s.state = "awaiting_mac";
            s.activity = "Check the Mac";
            changed = true;
        }
    return changed;
}

void Core::restore(const std::string& key, const std::string& value) {
    json j = json::parse(value, nullptr, false);
    if (!j.is_object()) return;
    if (key == "layout") {
        Layout next;
        if (parse_layout(j, next).empty()) layout = std::move(next);
    } else if (key == "settings") {
        parse_settings(j, settings);
    } else if (key == "focus") {
        // A running timer is restored paused: the time spent switched off is unknown.
        focus.length = number(j, "length_ms", Focus::standard, 1000, 86400000);
        focus.remaining = number(j, "remaining_ms", focus.length, 0, focus.length);
    }
}

bool Core::choose(const std::string& session, const std::string& request, const std::string& choice,
                  const std::string& label, int64_t now) {
    if (!is_live(now) || locked || reply.status == ReplyStatus::sending) return false;
    const Session* s = find(session);
    if (!s || !s->request || s->request->id != request || now >= s->request->expires_at) return false;
    const Request& r = *s->request;
    bool valid = choice == "mac";
    if (r.kind == "approval") valid |= choice == "deny" || (choice == "allow" && r.can_allow);
    if (r.kind == "question")
        for (size_t i = 0; i < r.options.size(); ++i) valid |= choice == "option:" + std::to_string(i);
    if (!valid) return false;
    reply = {ReplyStatus::sending, session, request, choice, label, {}, now};
    send_raw("decision", json{{"request", request}, {"choice", choice}}.dump());
    return true;
}

bool Core::act(const std::string& id, const std::string& name, const std::string& item, int64_t now) {
    if (!is_live(now) || locked || action.waiting) return false;
    const Widget* w = widget(id);
    if (!w || w->status == "unavailable" || w->status == "stale") return false;
    // Only actions and items the companion offered can be sent.
    if (std::none_of(w->actions.begin(), w->actions.end(), [&](auto& a) { return a.id == name; }) && name != "toggle_item") return false;
    if (name == "toggle_item" && std::none_of(w->items.begin(), w->items.end(), [&](auto& i) { return i.id == item && !item.empty(); })) return false;
    action = {id, name, "", true, now};
    send_raw("action", json{{"ref", ++ref_}, {"widget", id}, {"action", name}, {"item", item}}.dump());
    return true;
}

void Core::emit_focus(int64_t now) {
    send_raw("focus", json{{"length_ms", focus.length}, {"remaining_ms", focus.left(now)}, {"running", focus.started_at >= 0},
                           {"age_ms", std::max<int64_t>(0, now - focus.changed_at)}}.dump());
}

void Core::focus_action(FocusAction a, int64_t now) {
    if (a == FocusAction::pause) { focus.remaining = focus.left(now); focus.started_at = -1; }
    if (a == FocusAction::reset) { focus.remaining = focus.length; focus.started_at = -1; }
    if (a == FocusAction::start) {
        if (focus.left(now) == 0) focus.remaining = focus.length;
        focus.started_at = now;
    }
    focus.changed_at = now;
    if (save) save("focus", json{{"length_ms", focus.length}, {"remaining_ms", focus.left(now)}}.dump());
    if (online) emit_focus(now);  // Otherwise the exchange on reconnect settles it.
}

void Core::open_mac(const std::string& session) { if (online) send_raw("open_mac", json{{"session", session}}.dump()); }
void Core::clear_history() { if (online) send_raw("history_clear", "{}"); }

void Core::change_settings(const Settings& next) {
    settings = next;
    const auto value = settings_json(settings).dump();
    if (save) save("settings", value);
    if (online) send_raw("settings", value);
}

const Session* Core::find(const std::string& id) const {
    auto it = std::find_if(sessions.begin(), sessions.end(), [&](const Session& s) { return s.id == id; });
    return it == sessions.end() ? nullptr : &*it;
}
const Widget* Core::widget(const std::string& id) const {
    auto it = widgets.find(id);
    return it == widgets.end() ? nullptr : &it->second;
}
int Core::waiting() const {
    return static_cast<int>(std::count_if(sessions.begin(), sessions.end(), [](const Session& s) { return s.request.has_value(); }));
}

}  // namespace deskbar
