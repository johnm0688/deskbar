#include "ui.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <utility>

namespace deskbar {
namespace {

constexpr uint32_t orange = 0xFFB26B, blue = 0x94C5FF, green = 0x82E6BA, purple = 0xC7B0FF, red = 0xFF938A, plain = 0;
enum { p_dark, p_brown, p_blue, p_green, p_red, p_purple };
constexpr uint32_t palettes[2][6][2] = {
    {{0x24252B, 0x17181C}, {0x4A2F20, 0x241B18}, {0x1D3050, 0x151B2C}, {0x17443A, 0x15241F}, {0x3E2128, 0x2B1A1F}, {0x43306B, 0x231F36}},
    {{0xFFFFFF, 0xF4F4F7}, {0xFFE8D3, 0xFFF4EA}, {0xDCEBFF, 0xEEF5FF}, {0xD5F5E7, 0xEBFAF3}, {0xFFE0DD, 0xFFEFED}, {0xE9E0FF, 0xF4EFFF}}};

struct Theme { uint32_t bg, text, grey, tile, on_accent, track; };
constexpr Theme themes[2] = {{0x050506, 0xF5F5F7, 0xA9ABB3, 0x2B2C32, 0x101114, 0x45464E},
                             {0xDFE0E6, 0x15161A, 0x595B64, 0xF7F7FA, 0x101114, 0xC3C5CE}};
int theme_index = 0;
const Theme& theme() { return themes[theme_index]; }

// Font Awesome 5 glyphs included in the embedded icon font.
#define ICON_LIST "\xEF\x80\x8B"
#define ICON_CHECK "\xEF\x80\x8C"
#define ICON_POWER "\xEF\x80\x91"
#define ICON_COG "\xEF\x80\x93"
#define ICON_HOME "\xEF\x80\x95"
#define ICON_CLOCK "\xEF\x80\x97"
#define ICON_DOWNLOAD "\xEF\x80\x99"
#define ICON_SYNC "\xEF\x80\xA1"
#define ICON_CAMERA "\xEF\x80\xBD"
#define ICON_LEFT "\xEF\x81\x93"
#define ICON_RIGHT "\xEF\x81\x94"
#define ICON_PLUS "\xEF\x81\xA7"
#define ICON_MINUS "\xEF\x81\xA8"
#define ICON_WARN "\xEF\x81\xB1"
#define ICON_CALENDAR "\xEF\x81\xB3"
#define ICON_TASKS "\xEF\x82\xAE"
#define ICON_CLOUD "\xEF\x83\x82"
#define ICON_BOLT "\xEF\x83\xA7"
#define ICON_BULB "\xEF\x83\xAB"
#define ICON_BELL "\xEF\x83\xB3"
#define ICON_TERMINAL "\xEF\x84\xA0"
#define ICON_BRANCH "\xEF\x84\xA6"
#define ICON_SUN "\xEF\x86\x85"
#define ICON_WIFI "\xEF\x87\xAB"
#define ICON_TEMP "\xEF\x8B\x89"
#define ICON_TIMER "\xEF\x8B\xB2"
#define ICON_MUSIC "\xEF\x80\x81"
#define ICON_LOCK "\xEF\x80\xA3"
#define ICON_QUESTION "\xEF\x81\x99"
#define ICON_USB "\xEF\x8A\x87"
#define ICON_PLAY "\xEF\x81\x8B"
#define ICON_PAUSE "\xEF\x81\x8C"

const char* icon(const std::string& name) {
    static const std::map<std::string, const char*> icons{
        {"calendar", ICON_CALENDAR}, {"tasks", ICON_TASKS}, {"music", ICON_MUSIC}, {"weather", ICON_CLOUD}, {"light", ICON_BULB},
        {"climate", ICON_TEMP}, {"home", ICON_HOME}, {"branch", ICON_BRANCH}, {"call", ICON_CAMERA}, {"bell", ICON_BELL},
        {"power", ICON_BOLT}, {"list", ICON_LIST}, {"timer", ICON_TIMER}, {"clock", ICON_CLOCK}, {"settings", ICON_COG}};
    auto it = icons.find(name);
    return it == icons.end() ? ICON_LIST : it->second;
}

std::string clock_text(int64_t ms) {
    int64_t s = std::max<int64_t>(0, ms) / 1000;
    char out[48];
    if (s >= 3600) std::snprintf(out, sizeof out, "%lld:%02lld:%02lld", (long long)(s / 3600), (long long)(s / 60 % 60), (long long)(s % 60));
    else std::snprintf(out, sizeof out, "%02lld:%02lld", (long long)(s / 60), (long long)(s % 60));
    return out;
}
bool bright(uint32_t c) { return ((c >> 16) & 255) * 3 + ((c >> 8) & 255) * 6 + (c & 255) > 1280; }
bool waits(const Session& s) { return s.state.rfind("awaiting", 0) == 0; }
int state_palette(const Session& s) {
    if (s.state == "finished") return p_green;
    if (s.state == "failed" || s.state == "denied") return p_red;
    if (s.state == "working") return p_blue;
    return waits(s) ? p_brown : p_dark;
}
uint32_t state_color(const Session& s) {
    if (s.state == "finished") return green;
    if (s.state == "failed" || s.state == "denied") return red;
    if (s.state == "working") return blue;
    return waits(s) ? orange : plain;
}
int colour_palette(const std::string& c) {
    return c == "orange" ? p_brown : c == "blue" ? p_blue : c == "green" ? p_green : c == "red" ? p_red : c == "purple" ? p_purple : p_dark;
}
}  // namespace

int may_shorten = 0;

int text_width(const char* value, uint32_t length, const lv_font_t* f) {
    lv_point_t size;
    lv_text_get_size(&size, std::string(value, length).c_str(), f, 0, 0, LV_COORD_MAX, LV_TEXT_FLAG_NONE);
    return size.x;
}

bool breaks_word(const std::string& value, const lv_font_t* f, int w) {
    for (size_t at = 0; at < value.size();) {
        // LVGL wraps after any of these, so only the parts between them must fit.
        const size_t found = value.find_first_of(" \n" LV_TXT_BREAK_CHARS, at);
        const size_t end = found == std::string::npos ? value.size() : found + (value[found] == ' ' || value[found] == '\n' ? 0 : 1);
        if (end > at && text_width(value.c_str() + at, static_cast<uint32_t>(end - at), f) > w) return true;
        at = std::max(end, found == std::string::npos ? end : found + 1);
    }
    return false;
}

Metrics Metrics::make(int width, int height, int dpi) {
    Metrics m{width, height, std::clamp(dpi, 80, 400), Shape::wide, false, 1, 0};
    const float aspect = static_cast<float>(width) / static_cast<float>(height);
    m.shape = aspect >= 2.4f ? Shape::bar : aspect > 1.15f ? Shape::wide : Shape::tall;
    const float physical = static_cast<float>(m.dpi) / 225.f;
    const float units_w = static_cast<float>(width) / physical, units_h = static_cast<float>(height) / physical;
    // Smallest canvas each arrangement needs, in design units. Small panels get a simpler one.
    float need_w = 1500, need_h = 480;
    if (m.shape == Shape::wide) {
        m.compact = units_w < 760 || units_h < 500;
        need_w = m.compact ? 620.f : 900.f;
        need_h = m.compact ? 440.f : 560.f;
    } else if (m.shape == Shape::tall) {
        m.compact = units_h < 700;
        need_w = m.compact ? 440.f : 500.f;
        need_h = m.compact ? 580.f : 780.f;
    }
    m.scale = std::min({physical, static_cast<float>(width) / need_w, static_cast<float>(height) / need_h});
    // About 7 mm is the smallest comfortable target; larger panels follow the 96-unit design.
    m.touch = std::max(m.px(96), static_cast<int>(std::lround(7.0 * m.dpi / 25.4)));
    if (m.compact) m.touch = static_cast<int>(std::lround(7.0 * m.dpi / 25.4));
    return m;
}

Ui::Ui(Core& core, Platform platform, const FontSet& fonts, int width, int height, int dpi, bool demo)
    : core_(core), os_(std::move(platform)), font_data_(fonts), m_(Metrics::make(width, height, dpi)), demo_(demo) {
    core_.device.width = width;
    core_.device.height = height;
    core_.device.dpi = dpi;
    last_touch_ = os_.now();
    lv_obj_t* base = lv_screen_active();
    lv_obj_set_scrollable(base, false);
    lv_obj_add_event_cb(base, [](lv_event_t* e) {
        auto* indev = lv_indev_active();
        auto dir = lv_indev_get_gesture_dir(indev);
        if (dir != LV_DIR_LEFT && dir != LV_DIR_RIGHT) return;
        lv_indev_wait_release(indev);  // A swipe must never also press what is under it.
        static_cast<Ui*>(lv_event_get_user_data(e))->swipe(dir == LV_DIR_LEFT ? 1 : -1);
    }, LV_EVENT_GESTURE, this);
    // Covers everything: dims without a backlight, and swallows the tap that wakes the display.
    shade_ = lv_obj_create(lv_layer_top());
    lv_obj_remove_style_all(shade_);
    lv_obj_set_size(shade_, width, height);
    lv_obj_set_style_bg_color(shade_, lv_color_black(), 0);
    lv_obj_set_clickable(shade_, false);
}

void Ui::open(View view, std::string subject) {
    if (view != view_ || subject != subject_) scroll_ = 0;
    view_ = view;
    subject_ = std::move(subject);
    dirty_ = true;
}

void Ui::open_page(int page) {
    plan_screens();
    screen_index_ = std::clamp(page, 0, std::max(0, page_count() - 1));
    open(View::pages);
}

void Ui::swipe(int direction) {
    if (view_ == View::confirm || core_.device.mode != Mode::normal) return;
    if (view_ != View::pages) { back_to_pages(); return; }
    screen_index_ = std::clamp(screen_index_ + direction, 0, std::max(0, page_count() - 1));
    dirty_ = true;
}

std::string Ui::clock() const {
    auto t = os_.time(core_.settings.clock24 ? "%H:%M" : "%I:%M");
    return !core_.settings.clock24 && t.size() > 1 && t[0] == '0' ? t.substr(1) : t;
}
int Ui::minute_of_day() const {
    const auto t = os_.time("%H:%M");
    return t.size() == 5 && t[0] >= '0' && t[0] <= '9' ? std::atoi(t.c_str()) * 60 + std::atoi(t.c_str() + 3) : -1;
}

void Ui::apply_brightness() {
    const auto& s = core_.settings;
    int level = Settings::within(minute_of_day(), s.night_from, s.night_to) ? std::min(s.night_brightness, s.brightness) : s.brightness;
    if (asleep_) level = std::max(5, level / 5);
    if (level == applied_brightness_) return;
    applied_brightness_ = level;
    if (os_.backlight) os_.backlight(level);
    else lv_obj_set_style_bg_opa(shade_, static_cast<lv_opa_t>((100 - level) * 2), 0);
}

void Ui::update() {
    const auto now = os_.now();
    if (core_.tick(now)) dirty_ = true;
    bool touched = false;
    for (auto* i = lv_indev_get_next(nullptr); i; i = lv_indev_get_next(i))
        touched |= lv_indev_get_state(i) == LV_INDEV_STATE_PRESSED;
    if (touched) { last_touch_ = used_ = now; followed_ = false; }

    // A new request wakes the display unless quiet hours apply. It never changes a screen in use.
    const int waiting = core_.online ? core_.waiting() : 0;
    const auto& s = core_.settings;
    const bool quiet = Settings::within(minute_of_day(), s.quiet_from, s.quiet_to);
    if (waiting > last_waiting_ && s.alerts && !quiet) {
        if (asleep_) { screen_index_ = 0; view_ = View::pages; }
        last_touch_ = now;
        snoozed_until_ = 0;
    }
    if (waiting != last_waiting_) dirty_ = true;
    last_waiting_ = waiting;
    const bool sleep = s.idle_minutes > 0 && now - last_touch_ > s.idle_minutes * 60000LL && core_.device.mode == Mode::normal;
    if (sleep != asleep_ && !touched) {
        asleep_ = sleep;
        dirty_ = true;
        lv_obj_set_clickable(shade_, sleep);  // The first tap only wakes.
    }
    if (snoozed_until_ && now > snoozed_until_) { snoozed_until_ = 0; dirty_ = true; }
    if (core_.show && !waiting && !touched) follow(now);
    apply_brightness();

    // Never swap the control under a finger.
    if (dirty_ && !touched) { dirty_ = false; render(); }
    for (auto& l : live_) {
        auto value = l.value();
        if (value != l.last) { lv_label_set_text(l.label, value.c_str()); l.last = value; }
    }
}

// Turns to what the Mac suggests, unless someone used the display in the last half minute.
void Ui::follow(int64_t now) {
    const auto widget = *std::exchange(core_.show, std::nullopt);
    if (now - used_ < 30000 || (view_ != View::pages && !followed_)) return;
    if (widget.empty()) {
        if (followed_) open_page(0);
        followed_ = false;
        return;
    }
    plan_screens();
    for (size_t i = 0; i < screens_.size(); ++i)
        for (const auto& slot : screens_[i].slots)
            if (slot.widget == widget) { open_page(static_cast<int>(i)); followed_ = true; return; }
    if (core_.widget(widget)) { open(View::widget, widget); followed_ = true; }
}

// ---------------------------------------------------------------- Planning

// Turns the configured pages into screens that fit this panel. Tiles that do not fit move to
// an extra screen, so one dashboard works from 2.4 to 10.1 inches.
void Ui::plan_screens() {
    screens_.clear();
    const int cell_w = m_.px(m_.shape == Shape::bar ? 430 : m_.compact ? 420 : 400);
    const int cell_h = m_.px(m_.compact ? 330 : 300);
    const int cols = std::max(1, (m_.width - m_.px(20)) / cell_w);
    const int rows = m_.shape == Shape::bar ? 1 : std::max(1, (m_.height - m_.px(60)) / cell_h);
    const int capacity = std::min(12, cols * rows);
    for (int p = 0; p < static_cast<int>(core_.layout.pages.size()); ++p) {
        const auto& tiles = core_.layout.pages[static_cast<size_t>(p)].tiles;
        std::vector<Slot> slots;
        const int others = static_cast<int>(tiles.size()) - 1;
        for (const auto& t : tiles) {
            if (t.widget != "sessions") { slots.push_back({t.widget, std::min(t.span, cols), -1}); continue; }
            // Session cards share whatever room the other tiles leave, at least one.
            const int have = core_.online ? static_cast<int>(core_.sessions.size()) : 0;
            const int room = std::max(1, std::min(capacity - others, m_.shape == Shape::bar ? cols - others : capacity));
            const int count = std::clamp(have, 1, room);
            for (int i = 0; i < count; ++i) slots.push_back({"sessions", count == 1 ? std::min(t.span, cols) : 1, have ? i : -1});
        }
        Screen screen{p, {}};
        int used = 0;
        for (auto& slot : slots) {
            if (used + slot.span > capacity && !screen.slots.empty()) { screens_.push_back(screen); screen.slots.clear(); used = 0; }
            used += slot.span;
            screen.slots.push_back(slot);
        }
        if (!screen.slots.empty()) screens_.push_back(screen);
    }
    screen_index_ = std::clamp(screen_index_, 0, std::max(0, page_count() - 1));
}

void Ui::render() {
    live_.clear();
    if (list_) scroll_ = lv_obj_get_scroll_y(list_);
    list_ = nullptr;
    if (root_) lv_obj_delete(root_);
    for (auto* i : images_) { lv_image_cache_drop(i); delete i; }
    images_.clear();
    back_.reset();
    theme_index = core_.settings.light ? 1 : 0;
    lv_obj_set_style_bg_color(lv_screen_active(), lv_color_hex(theme().bg), 0);
    root_ = lv_obj_create(lv_screen_active());
    lv_obj_remove_style_all(root_);
    lv_obj_set_size(root_, m_.width, m_.height);
    lv_obj_set_scrollable(root_, false);
    plan_screens();

    if (core_.online) clock_only_ = false;
    const bool replying = core_.reply.status != ReplyStatus::none;
    const bool agents = view_ == View::session || view_ == View::options || view_ == View::activity || view_ == View::sessions;
    if (core_.device.mode != Mode::normal) system_view();
    else if (asleep_) { sleeping_view_ = true; ambient(); sleeping_view_ = false; }
    else if (clock_only_) ambient();
    else if (!core_.online && !replying && agents) offline();
    else if (core_.locked && agents)
        message(p_dark, ICON_LOCK, "Private", purple, "Mac locked", "Unlock it to see sessions and reply.", {}, true);
    else switch (view_) {
        case View::pages: render_page(); break;
        case View::session: session(); break;
        case View::options: options(); break;
        case View::activity: activity_view(); break;
        case View::sessions: session_list(); break;
        case View::widget: widget_view(); break;
        case View::focus: focus_view(); break;
        case View::ambient: ambient(); break;
        case View::controls: controls(); break;
        case View::device: device_view(); break;
        case View::confirm: confirm_view(); break;
    }
    if (list_) { lv_obj_update_layout(list_); lv_obj_scroll_to_y(list_, scroll_, LV_ANIM_OFF); }

    // Page dots, or the reason the last action failed.
    const int dot = std::max(5, m_.px(14)), y = m_.height - m_.px(28);
    if (!core_.action.message.empty()) {
        text(root_, core_.action.message, font(Weight::text, 28), tone(orange), {m_.px(20), m_.height - m_.px(42), m_.width - m_.px(40), m_.px(38)}, true);
    } else if (page_count() > 1 && core_.device.mode == Mode::normal) {
        const int on = dot * 3, space = dot, n = page_count();
        int x = m_.compact && m_.shape == Shape::tall ? m_.px(20) : (m_.width - (n - 1) * (dot + space) - on) / 2;
        for (int i = 0; i < n; ++i) {
            const bool here = i == screen_index_;
            box(root_, {x, y, here ? on : dot, dot}, here ? theme().text : theme().track, dot / 2);
            x += (here ? on : dot) + space;
        }
    }
    if (demo_) {
        const int w = m_.px(110);
        text(root_, "DEMO", font(Weight::label, 24), tone(orange), {m_.width - w, m_.height - m_.px(38), w - m_.px(10), m_.px(34)});
    }
}

// ---------------------------------------------------------------- Building blocks

const lv_font_t* Ui::font(Weight weight, float units) {
    // Never smaller than 12 pixels or 1.6 mm, whichever is larger.
    const int size = std::max({12, static_cast<int>(std::lround(1.6 * m_.dpi / 25.4)), m_.px(units)});
    const auto key = std::make_pair(static_cast<int>(weight), size);
    if (auto it = fonts_.find(key); it != fonts_.end()) return it->second;
    auto make = [size](FontData d) { return lv_tiny_ttf_create_data(d.data, d.size, size); };
    const auto icon_key = std::make_pair(-1, size);
    if (!fonts_.count(icon_key)) fonts_[icon_key] = make(font_data_.icons);
    auto* f = make(weight == Weight::text ? font_data_.text : weight == Weight::label ? font_data_.label
                   : weight == Weight::mono ? font_data_.mono : font_data_.title);
    if (!f) return LV_FONT_DEFAULT;  // Out of memory: still legible.
    f->fallback = fonts_[icon_key];
    fonts_[key] = f;
    return f;
}

int Ui::measure(const std::string& value, const lv_font_t* f, int w) const {
    lv_point_t size;
    lv_text_get_size(&size, value.c_str(), f, 0, 0, w, LV_TEXT_FLAG_NONE);
    return size.x > w ? 1 << 20 : size.y;  // An unbreakable word that is too wide does not fit.
}

// The largest size at which the whole text fits. The flag is false if even the smallest does not.
std::pair<const lv_font_t*, bool> Ui::fit(const std::string& value, Weight weight, int w, int h, int max_units) {
    static constexpr int ladder[] = {180, 150, 124, 100, 78, 66, 58, 50, 42, 36, 30, 26, 22};
    const lv_font_t* f = nullptr;
    for (int units : ladder) {
        if (units > max_units) continue;
        f = font(weight, static_cast<float>(units));
        const int needed = measure(value, f, w);
        // Prefer one or two large lines over filling the card.
        const int lines = units >= 78 ? 1 : units >= 50 ? 2 : 100;
        if (weight != Weight::mono && breaks_word(value, f, w)) continue;
        if (needed <= h && needed <= lines * lv_font_get_line_height(f)) return {f, true};
    }
    return {f, false};
}

lv_obj_t* Ui::box(lv_obj_t* parent, Rect r, uint32_t color, int radius) {
    lv_obj_t* o = lv_obj_create(parent);
    lv_obj_remove_style_all(o);
    lv_obj_set_pos(o, r.x, r.y);
    lv_obj_set_size(o, std::max(1, r.w), std::max(1, r.h));
    lv_obj_set_style_radius(o, radius, 0);
    lv_obj_set_style_bg_opa(o, LV_OPA_COVER, 0);
    lv_obj_set_style_bg_color(o, lv_color_hex(color), 0);
    lv_obj_set_scrollable(o, false);
    lv_obj_set_clickable(o, false);
    return o;
}

lv_obj_t* Ui::text(lv_obj_t* parent, const std::string& value, const lv_font_t* f, uint32_t color, Rect r, bool centre) {
    lv_obj_t* l = lv_label_create(parent);
    lv_obj_set_style_text_font(l, f, 0);
    lv_obj_set_style_text_color(l, lv_color_hex(color ? color : theme().text), 0);
    if (centre) lv_obj_set_style_text_align(l, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_set_pos(l, r.x, r.y);
    lv_obj_set_size(l, r.w, std::max(r.h, static_cast<int>(lv_font_get_line_height(f))));
    lv_label_set_long_mode(l, LV_LABEL_LONG_MODE_DOTS);
    lv_label_set_text(l, value.c_str());
    return l;
}

void Ui::on_click(lv_obj_t* o, Action click, Action hold) {
    struct Actions { Action click, hold; };
    lv_obj_set_clickable(o, true);
    auto* stored = new Actions{std::move(click), std::move(hold)};
    lv_obj_add_event_cb(o, [](lv_event_t* e) {
        auto* a = static_cast<Actions*>(lv_event_get_user_data(e));
        switch (lv_event_get_code(e)) {
            case LV_EVENT_DELETE: delete a; break;
            case LV_EVENT_CLICKED: if (a->click) a->click(); break;
            case LV_EVENT_LONG_PRESSED:
                if (a->hold) { lv_indev_wait_release(lv_indev_active()); a->hold(); }
                break;
            default: break;
        }
    }, LV_EVENT_ALL, stored);
}

Ui::Card Ui::card(Rect r, int palette, Action action, Action hold) {
    lv_obj_t* c = box(root_, r, palettes[theme_index][palette][0], m_.px(34));
    lv_obj_set_style_bg_grad_color(c, lv_color_hex(palettes[theme_index][palette][1]), 0);
    // 16-bit panels show these gentle gradients as coloured bands.
    if (lv_display_get_color_format(lv_display_get_default()) != LV_COLOR_FORMAT_RGB565) lv_obj_set_style_bg_grad_dir(c, LV_GRAD_DIR_HOR, 0);
    lv_obj_set_style_border_width(c, std::max(1, m_.px(2)), 0);
    lv_obj_set_style_border_color(c, lv_color_hex(theme().text), 0);
    lv_obj_set_style_border_opa(c, 18, 0);
    if (action || hold) {
        lv_obj_set_style_border_opa(c, 110, LV_STATE_PRESSED);
        on_click(c, std::move(action), std::move(hold));
    }
    const int pad = m_.px(m_.compact ? 28 : r.w < m_.px(420) ? 32 : 44), v = m_.px(m_.compact ? 20 : 34);
    return {c, pad, r.w - 2 * pad - 2 * std::max(1, m_.px(2)), v, r.h - v - 2 * std::max(1, m_.px(2))};
}

void Ui::head(Card& c, const char* icon_text, const std::string& value, uint32_t color) {
    const auto* f = font(Weight::label, m_.compact ? 38 : 42);
    const int h = lv_font_get_line_height(f), gap = m_.px(62);
    c.bottom = std::max(c.bottom, c.top + h);
    text(c.obj, icon_text, f, tone(color), {c.x, c.top, gap, h});
    lv_obj_set_user_data(text(c.obj, value, f, tone(color), {c.x + gap, c.top, c.w - gap, h}), &may_shorten);
    c.top += h + m_.px(8);
}

void Ui::agent_head(Card& c, const Session& s, bool project) {
    const bool codex = s.provider == "codex";
    std::string name = codex ? "Codex" : "Claude Code";
    if (project) {
        // The icon and colour already identify the agent, so the project wins when space is short.
        const auto full = name + "  /  " + s.project;
        const auto* f = font(Weight::label, m_.compact ? 38 : 42);
        name = text_width(full.c_str(), static_cast<uint32_t>(full.size()), f) <= c.w - m_.px(62) ? full : s.project;
    }
    head(c, codex ? ICON_TERMINAL : ICON_BOLT, name, codex ? blue : orange);
}

// Returns null when the card is too short: the main text matters more.
lv_obj_t* Ui::foot(Card& c, const std::string& value, uint32_t color) {
    const auto* f = font(Weight::text, m_.compact ? 34 : 38);
    const int h = lv_font_get_line_height(f);
    if (c.bottom - c.top < h + m_.px(64)) return nullptr;
    c.bottom -= h;
    auto* l = text(c.obj, value, f, color ? tone(color) : theme().grey, {c.x, c.bottom, c.w, h});
    lv_obj_set_user_data(l, &may_shorten);
    c.bottom -= m_.px(8);
    return l;
}

// Fills the middle of the card. Returns false if some of the text had to be cut.
bool Ui::body(Card& c, const std::string& value, Weight weight, uint32_t color, int max_units) {
    const int h = c.bottom - c.top;
    const auto [f, complete] = fit(value, weight, c.w, h, max_units);
    const int used = complete ? measure(value, f, c.w) : h / lv_font_get_line_height(f) * lv_font_get_line_height(f);
    text(c.obj, value, f, color ? tone(color) : theme().text, {c.x, c.top + std::max(0, (h - used) / 2), c.w, std::max(used, 1)});
    c.top = c.bottom;
    return complete;
}

// A changing number. The size suits the widest value so it never jumps.
void Ui::number(Card& c, std::function<std::string()> value, const std::string& widest, int max_units) {
    const int h = c.bottom - c.top;
    const auto [f, ok] = fit(widest, Weight::title, c.w, h, max_units);
    const int line = lv_font_get_line_height(f);
    auto* label = text(c.obj, value(), f, plain, {c.x, c.top + std::max(0, (h - line) / 2), c.w, line});
    live(label, std::move(value));
    c.top = c.bottom;
}

void Ui::bar(Card& c, double fraction, uint32_t color) {
    const int h = std::max(4, m_.px(14));
    if (c.bottom - c.top < h + m_.px(76)) return;
    c.bottom -= h + m_.px(6);
    box(c.obj, {c.x, c.bottom, c.w, h}, theme().track, h / 2);
    box(c.obj, {c.x, c.bottom, std::max(h, static_cast<int>(c.w * std::clamp(fraction, 0.0, 1.0))), h}, tone(color), h / 2);
    c.bottom -= m_.px(10);
}

void Ui::row(Card& c, std::vector<Button> buttons) {
    if (buttons.empty()) return;
    const int h = std::max(m_.touch, m_.px(m_.compact ? 96 : 112)), gap = m_.px(18);
    c.bottom -= h;
    // Controls marked apart keep a wider space before them.
    int extra = 0;
    for (auto& b : buttons) extra += b.apart ? m_.px(44) : 0;
    const int n = static_cast<int>(buttons.size()), w = (c.w - (n - 1) * gap - extra) / n;
    int x = c.x;
    for (auto& b : buttons) {
        if (b.apart) x += m_.px(44);
        button(c.obj, {x, c.bottom, w, h}, b);
        x += w + gap;
    }
    c.bottom -= m_.px(14);
}

lv_obj_t* Ui::button(lv_obj_t* parent, Rect r, const Button& b) {
    const uint32_t color = b.color ? b.color : theme().tile;
    lv_obj_t* o = box(parent, r, color, m_.px(26));
    lv_obj_set_style_bg_color(o, lv_color_mix(lv_color_white(), lv_color_hex(color), 70), LV_STATE_PRESSED);
    const int inset = m_.px(12), w = r.w - 2 * inset;
    const auto [f, ok] = fit(b.text, Weight::label, w, r.h - m_.px(8), m_.compact ? 38 : 42);
    const int h = std::min(r.h, measure(b.text, f, w));
    text(o, b.text, f, bright(color) ? theme().on_accent : theme().text, {inset, std::max(0, (r.h - h) / 2), w, h}, true);
    if (b.disabled || !b.action) lv_obj_set_style_opa(o, LV_OPA_50, 0);
    else on_click(o, b.action);
    return o;
}

void Ui::live(lv_obj_t* l, std::function<std::string()> value) { live_.push_back({l, std::move(value), "\x01"}); }

lv_obj_t* Ui::list(Rect r) {
    auto* o = box(root_, r, theme().bg, 0);
    lv_obj_set_style_bg_opa(o, LV_OPA_TRANSP, 0);
    lv_obj_set_scrollable(o, true);
    lv_obj_set_scroll_dir(o, LV_DIR_VER);
    lv_obj_set_gesture_bubble(o, true);
    list_ = o;
    return o;
}

void Ui::art(Card& c, const Widget& w) {
    const int size = std::min(c.w, c.bottom - c.top);
    if (w.art.empty() || size < 16) return;
    auto* d = new lv_image_dsc_t{};
    d->header.magic = LV_IMAGE_HEADER_MAGIC;
    d->header.cf = LV_COLOR_FORMAT_RGB565;
    d->header.w = static_cast<uint32_t>(w.art_w);
    d->header.h = static_cast<uint32_t>(w.art_h);
    d->header.stride = static_cast<uint32_t>(w.art_w * 2);
    d->data = w.art.data();
    d->data_size = static_cast<uint32_t>(w.art.size());
    images_.push_back(d);
    auto* image = lv_image_create(c.obj);
    lv_image_set_src(image, d);
    lv_obj_set_size(image, size, size);
    lv_image_set_inner_align(image, LV_IMAGE_ALIGN_STRETCH);
    lv_image_set_antialias(image, true);
    lv_obj_set_pos(image, c.x + (c.w - size) / 2, c.top + (c.bottom - c.top - size) / 2);
}

// May return fewer areas than asked for. Callers put the most important content first.
std::vector<Ui::Rect> Ui::split(Rect r, int n) const {
    std::vector<Rect> out;
    const int gap = m_.px(18);
    if (m_.shape == Shape::tall) n = std::clamp((r.h + gap) / (m_.px(230) + gap), 1, n);
    else n = std::clamp((r.w + gap) / (m_.px(330) + gap), 1, n);
    for (int i = 0; i < n; ++i) {
        if (m_.shape == Shape::tall) {
            const int h = (r.h - (n - 1) * gap) / n;
            out.push_back({r.x, r.y + i * (h + gap), r.w, h});
        } else {
            const int w = (r.w - (n - 1) * gap) / n;
            out.push_back({r.x + i * (w + gap), r.y, w, r.h});
        }
    }
    return out;
}

Ui::Frame Ui::frame(bool back, int buttons, bool wide_actions) {
    const int edge = m_.px(20), gap = m_.px(18), foot_h = m_.px(45);
    Rect area{edge, edge, m_.width - 2 * edge, m_.height - edge - foot_h};
    if (back) {
        Button b{ICON_LEFT, plain, [this] {
            core_.dismiss_reply();
            if (view_ == View::options || view_ == View::activity) open(subject_.empty() ? View::pages : View::session, subject_);
            else back_to_pages();
        }};
        if (m_.shape == Shape::tall && m_.compact && buttons > 0) {
            // Small upright panels put Back in the action grid, which leaves a row more for content.
            back_ = b;
            ++buttons;
        } else if (m_.shape == Shape::tall) {
            const int h = std::max(m_.touch, m_.px(100));
            button(root_, {area.x, area.y, area.w, h}, b);
            area.y += h + gap;
            area.h -= h + gap;
        } else {
            const int w = std::max(m_.touch, m_.px(m_.compact ? 84 : 126));
            button(root_, {area.x, area.y, w, area.h}, b);
            area.x += w + gap;
            area.w -= w + gap;
        }
    }
    if (buttons == 0) return {area, {0, 0, 0, 0}};
    Rect main = area, act = area;
    if (m_.shape == Shape::bar) {
        const bool crowded = (area.h - (buttons - 1) * gap) / buttons < m_.touch;
        act.w = m_.px(wide_actions || crowded ? 744 : 560);
        act.x = area.x + area.w - act.w;
        main.w = area.w - act.w - gap;
    } else {
        const bool stack = m_.shape == Shape::tall;
        const int h = std::max(m_.touch, m_.px(stack ? 112 : m_.compact ? 104 : 130));
        // Upright panels stack their actions, in two columns when one would crowd out the content.
        const auto stacked = [&](int rows) { return rows * h + (rows - 1) * gap + (wide_actions ? m_.px(26) : 0); };
        act.h = !stack ? (m_.compact && buttons > 3 ? 2 * h + gap : h) : m_.compact || stacked(buttons) > area.h / 2 ? stacked((buttons + 1) / 2) : stacked(buttons);
        act.y = area.y + area.h - act.h;
        main.h = area.h - act.h - gap;
    }
    return {main, act};
}

void Ui::actions(Rect r, std::vector<Button> buttons) {
    if (buttons.empty()) return;
    if (back_) buttons.insert(buttons.begin(), *std::exchange(back_, std::nullopt));
    const int gap = m_.px(18), n = static_cast<int>(buttons.size());
    int apart = 0;
    for (auto& b : buttons) apart += b.apart ? 1 : 0;
    if (m_.shape == Shape::bar) {
        // Anything kept apart gets its own column with a wide gap.
        const int separate = apart ? m_.px(300) : 0, wide = apart ? m_.px(44) : 0;
        const int all = r.w - separate - wide, k = std::max(1, n - apart);
        // Two columns when one would make the buttons too short.
        const int columns = (r.h - (k - 1) * gap) / k < m_.touch ? 2 : 1, rows = (k + columns - 1) / columns;
        const int w = (all - (columns - 1) * gap) / columns, h = (r.h - (rows - 1) * gap) / rows;
        int i = 0;
        for (auto& b : buttons) {
            if (b.apart) button(root_, {r.x + all + wide, r.y, separate, r.h}, b);
            else {
                const bool alone = i == k - 1 && i % columns == 0;
                button(root_, {r.x + i % columns * (w + gap), r.y + i / columns * (h + gap), alone ? all : w, h}, b);
                ++i;
            }
        }
        return;
    }
    const int extra = m_.px(26);
    const bool stack = m_.shape == Shape::tall;
    if (stack ? m_.compact || (r.h - (n - 1) * gap - apart * extra) / n < m_.touch : m_.compact && n > 3) {
        const int rows = (n + 1) / 2, w = (r.w - gap) / 2, before = stack && apart ? extra : 0;
        const int h = (r.h - (rows - 1) * gap - before) / rows;
        for (int i = 0; i < n; ++i) {
            const bool last = i == n - 1 && n % 2;
            // Keep the extra space before the final row, where any separate action sits.
            const int y = r.y + i / 2 * (h + gap) + (i / 2 == rows - 1 ? before : 0);
            button(root_, {r.x + i % 2 * (w + gap), y, last ? r.w : w, h}, buttons[static_cast<size_t>(i)]);
        }
        return;
    }
    const int size = ((stack ? r.h : r.w) - (n - 1) * gap - apart * extra) / n;
    int at = stack ? r.y : r.x;
    for (auto& b : buttons) {
        if (b.apart) at += extra;
        button(root_, stack ? Rect{r.x, at, r.w, size} : Rect{at, r.y, size, r.h}, b);
        at += size + gap;
    }
}

uint32_t Ui::accent(const std::string& name) const {
    return name == "orange" ? orange : name == "blue" ? blue : name == "green" ? green : name == "red" ? red : name == "purple" ? purple : theme().grey;
}
uint32_t Ui::tone(uint32_t c) const {
    if (!theme_index) return c;
    switch (c) {  // Darker accents keep their contrast on light cards.
        case orange: return 0x9A4A00;
        case blue: return 0x0B5CAD;
        case green: return 0x0B6B47;
        case purple: return 0x5B3BB0;
        case red: return 0xB3261E;
        default: return c;
    }
}

void Ui::message(int palette, const char* icon_text, const std::string& title, uint32_t color, const std::string& main,
                 const std::string& note, std::vector<Button> buttons, bool with_back) {
    const auto f = frame(with_back, static_cast<int>(buttons.size()));
    auto c = card(f.main, palette);
    head(c, icon_text, title, color);
    if (!note.empty()) {
        // Notes may wrap: they carry instructions.
        const auto* nf = font(Weight::text, m_.compact ? 32 : 36);
        const int h = std::min<int>(measure(note, nf, c.w), (c.bottom - c.top) / 2 / lv_font_get_line_height(nf) * lv_font_get_line_height(nf));
        c.bottom -= h;
        text(c.obj, note, nf, theme().grey, {c.x, c.bottom, c.w, h});
        c.bottom -= m_.px(8);
    }
    body(c, main);
    actions(f.actions, buttons);
}

// ---------------------------------------------------------------- Dashboard pages

void Ui::render_page() {
    if (screens_.empty()) return;
    const auto& screen = screens_[static_cast<size_t>(screen_index_)];
    const auto area = frame(false, 0).main;
    const int gap = m_.px(18), n = static_cast<int>(screen.slots.size());
    const int cell_w = m_.px(m_.shape == Shape::bar ? 430 : m_.compact ? 420 : 400);
    const int cols = std::max(1, (m_.width - m_.px(20)) / cell_w);
    int total = 0;
    for (auto& s : screen.slots) total += s.span;
    // Balance the rows, then let each row fill its width.
    const int rows = m_.shape == Shape::bar ? 1 : m_.shape == Shape::tall ? std::max((total + cols - 1) / cols, std::min(n, std::max(1, area.h / m_.px(430))))
                                                                          : (total + cols - 1) / cols;
    const int per_row = std::max(1, (total + rows - 1) / rows);
    std::vector<std::vector<Slot>> lines(1);
    int used = 0;
    for (auto& s : screen.slots) {
        if (used > 0 && used + s.span > per_row && m_.shape != Shape::bar) { lines.emplace_back(); used = 0; }
        lines.back().push_back(s);
        used += s.span;
    }
    const int count = static_cast<int>(lines.size()), h = (area.h - (count - 1) * gap) / count;
    int y = area.y;
    for (auto& line : lines) {
        int spans = 0;
        for (auto& s : line) spans += s.span;
        const int unit = area.w - (static_cast<int>(line.size()) - 1) * gap;
        int x = area.x, left = unit;
        for (size_t i = 0; i < line.size(); ++i) {
            const int w = i + 1 == line.size() ? left : unit * line[i].span / spans;
            tile(line[i], {x, y, w, h});
            x += w + gap;
            left -= w;
        }
        y += h + gap;
    }
}

void Ui::tile(const Slot& slot, Rect r) {
    if (slot.widget == "sessions") {
        if (!core_.online) {
            auto c = card(r, p_brown, [this] { open(View::sessions); });
            head(c, ICON_WARN, core_.ever_online ? "Connection lost" : "Not connected", orange);
            foot(c, core_.last_sync >= 0 ? "Work continues on the Mac" : "Open Deskbar on your Mac", plain);
            body(c, "Mac offline");
        } else if (core_.locked) {
            auto c = card(r, p_dark);
            head(c, ICON_LOCK, "Private", purple);
            body(c, "Mac locked");
        } else if (slot.session < 0 || slot.session >= static_cast<int>(core_.sessions.size())) {
            auto c = card(r, p_dark);
            head(c, ICON_BOLT, "Deskbar", orange);
            foot(c, "Start a session on your Mac", plain);
            body(c, "No active sessions");
        } else {
            session_tile(core_.sessions[static_cast<size_t>(slot.session)], r);
        }
        return;
    }
    if (slot.widget == "clock") {
        const int shown = static_cast<int>(std::count_if(screens_[static_cast<size_t>(screen_index_)].slots.begin(),
                                                         screens_[static_cast<size_t>(screen_index_)].slots.end(),
                                                         [](const Slot& s) { return s.session >= 0; }));
        const int more = core_.online && shown ? std::max(0, core_.total - shown) : 0;
        int waiting = 0;
        for (size_t i = static_cast<size_t>(shown); i < core_.sessions.size(); ++i) waiting += core_.sessions[i].request ? 1 : 0;
        if (!shown && core_.online) waiting = core_.waiting();
        const bool alert = waiting > 0 && !snoozed_until_;
        auto c = card(r, p_dark, [this, more, alert] { open(more > 0 || alert ? View::sessions : View::ambient); },
                      [this] { snoozed_until_ = os_.now() + 10 * 60000; dirty_ = true; });
        head(c, ICON_CLOCK, os_.time("%a %d %b"), purple);
        if (alert) foot(c, "+" + std::to_string(waiting) + " waiting", orange);
        else if (more > 0) foot(c, "+" + std::to_string(more) + " more", plain);
        number(c, [this] { return clock(); }, "00:00", 124);
        return;
    }
    if (slot.widget == "focus") {
        const bool running = core_.focus.started_at >= 0;
        auto c = card(r, running ? p_purple : p_dark, [this] { open(View::focus); });
        head(c, ICON_TIMER, "Focus", purple);
        foot(c, running ? "Running" : core_.focus.remaining == 0 ? "Complete" : "Tap to start", plain);
        bar(c, static_cast<double>(core_.focus.left(os_.now())) / static_cast<double>(core_.focus.length), purple);
        number(c, [this] { return clock_text(core_.focus.left(os_.now()) + 999); }, "00:00", 100);
        return;
    }
    if (slot.widget == "controls") {
        auto c = card(r, p_dark, [this] { open(View::controls); });
        head(c, ICON_COG, "Display", purple);
        foot(c, core_.online ? "Connected" : "Mac offline", core_.online ? green : orange);
        body(c, "Controls");
        return;
    }
    widget_tile(slot.widget, r);
}

void Ui::session_tile(const Session& s, Rect r) {
    auto c = card(r, state_palette(s), [this, id = s.id] { open(View::session, id); }, [this, id = s.id] { open(View::options, id); });
    agent_head(c, s, false);
    if (s.request && !snoozed_until_) {
        // The whole card is the target. This pill is only a cue.
        const int h = std::min(m_.px(88), (c.bottom - c.top) / 2);
        c.bottom -= h;
        auto* pill = box(c.obj, {c.x, c.bottom, std::min(c.w, m_.px(470)), h}, orange, h / 2);
        const bool asks = s.request->kind == "question";
        const int w = std::min(c.w, m_.px(470)) - m_.px(40);
        std::string cue = std::string(asks ? "Answer question" : "Review request") + "  " ICON_RIGHT;
        if (text_width(cue.c_str(), static_cast<uint32_t>(cue.size()), font(Weight::label, 36)) > w) cue = std::string(asks ? "Answer" : "Review") + "  " ICON_RIGHT;
        const auto [f, ok] = fit(cue, Weight::label, w, h, 42);
        const int line = lv_font_get_line_height(f);
        text(pill, cue, f, theme().on_accent, {m_.px(20), (h - line) / 2, w, line}, true);
        c.bottom -= m_.px(8);
    } else {
        foot(c, s.activity, state_color(s));
    }
    body(c, s.project);
}

void Ui::widget_tile(const std::string& id, Rect r) {
    const Widget* w = core_.widget(id);
    if (!w) {
        auto c = card(r, p_dark);
        head(c, ICON_LIST, id.empty() ? "Empty" : id, plain);
        foot(c, core_.online ? "Set up on your Mac" : "Waiting for the Mac", plain);
        body(c, "No data", Weight::title, theme().grey);
        return;
    }
    const bool usable = w->status == "live" || w->status == "sample";
    const bool pending = core_.action.waiting && core_.action.widget == id;
    // One-tap widgets act directly. Everything else opens.
    const bool direct = w->kind == "toggle" && !w->actions.empty() && w->actions[0].confirm.empty();
    auto c = card(r, usable ? colour_palette(w->color) : p_dark, [this, id, direct] {
        const Widget* now = core_.widget(id);
        if (direct && now && !now->actions.empty()) start_action(*now, now->actions[0]);
        else open(View::widget, id);
    }, [this, id] { open(View::widget, id); });
    head(c, icon(w->icon), w->title, usable ? accent(w->color) : orange);
    std::string note = w->detail;
    if (pending) note = "Waiting for the Mac";
    else if (w->status == "sample") note = "Sample data";
    else if (w->status == "stale") note = "Not up to date";
    foot(c, note, pending || w->status == "stale" ? orange : plain);
    if (w->kind == "stepper" && w->actions.size() >= 2 && usable && r.h >= m_.px(360) && r.w >= m_.px(360)) {
        std::vector<Button> buttons;
        for (size_t i = 0; i < 2; ++i)
            buttons.push_back({w->actions[i].style == "minus" ? ICON_MINUS : ICON_PLUS, plain, [this, id, i] {
                if (auto* now = core_.widget(id); now && i < now->actions.size()) start_action(*now, now->actions[i]);
            }});
        row(c, buttons);
    }
    if (w->progress >= 0) bar(c, w->progress, accent(w->color));
    body(c, w->value.empty() ? w->title : w->value, Weight::title, usable ? plain : theme().grey);
}

// ---------------------------------------------------------------- Coding sessions

void Ui::choose(const Session& s, const std::string& choice, const std::string& label) {
    // Ignore taps aimed at whatever was here a moment ago.
    if (!s.request || os_.now() - shown_at_ < 400) return;
    core_.choose(s.id, s.request->id, choice, label, os_.now());
    dirty_ = true;
}

void Ui::request(const Session& s) {
    const Request& r = *s.request;
    if (shown_request_ != r.id) { shown_request_ = r.id; shown_at_ = os_.now(); }
    const bool question = r.kind == "question";
    std::vector<Button> buttons;
    if (question) {
        for (size_t i = 0; i < r.options.size(); ++i)
            buttons.push_back({r.options[i], i == 0 ? blue : plain, [this, s, i] { choose(s, "option:" + std::to_string(i), s.request->options[i]); }});
        buttons.push_back({m_.compact ? "On Mac" : "Answer on Mac", plain, [this, s] { choose(s, "mac", "Continue on the Mac"); }});
    } else {
        buttons.push_back({"Deny", plain, [this, s] { choose(s, "deny", "Request denied"); }});
        buttons.push_back({m_.compact ? "On Mac" : "Review on Mac", r.can_allow ? plain : orange, [this, s] { choose(s, "mac", "Continue on the Mac"); }});
        buttons.push_back({m_.compact ? "Allow" : "Allow once", r.can_allow ? orange : plain, {}, true, true});
    }
    const auto f = frame(true, static_cast<int>(buttons.size()), !question);
    auto c = card(f.main, question ? p_blue : p_brown);
    agent_head(c, s, true);
    auto* note = foot(c, "", plain);
    bool complete;
    if (question || r.body.empty()) {
        complete = body(c, r.title);
    } else {
        // The command matters most, so it gets the larger share.
        Card upper = c;
        upper.bottom = c.top + (c.bottom - c.top) * (m_.compact ? 40 : 48) / 100;
        // A short card still gives the title one whole line, never half of one.
        upper.bottom = std::max(upper.bottom, c.top + static_cast<int>(lv_font_get_line_height(font(Weight::title, 30))));
        const int line = lv_font_get_line_height(font(Weight::title, 30));
        if (!fit(r.body, Weight::mono, c.w, c.bottom - upper.bottom, 48).second) upper.bottom = c.top + line;
        body(upper, r.title);
        c.top = upper.bottom;
        complete = body(c, r.body, Weight::mono, plain, 48);
    }
    // Never offer Allow unless the whole command is readable and its folder is shown.
    const bool can_allow = !question && r.can_allow && complete && note;
    if (!question) {
        buttons[2].disabled = !can_allow;
        buttons[2].color = can_allow ? orange : plain;
        if (can_allow) buttons[2].action = [this, s] { choose(s, "allow", "Allowed once"); };
        else if (r.can_allow) buttons[1].color = orange;
    }
    const std::string reason = question ? (complete ? "" : "Read it in full on the Mac")
                               : !complete ? "Too long to show in full" : r.can_allow ? r.folder : r.reason;
    // When space is short the folder wins over the countdown, keeping its end: that is the part that differs.
    std::string place = reason;
    bool only_place = false;
    if (can_allow) {
        const auto* nf = lv_obj_get_style_text_font(note, LV_PART_MAIN);
        const auto fits = [&](const std::string& t) { return text_width(t.c_str(), static_cast<uint32_t>(t.size()), nf) <= c.w; };
        only_place = !fits("Waiting  ·  +9 queued  ·  " + reason);
        for (size_t cut = 1; only_place && !fits(place) && cut < reason.size(); ++cut)
            if ((static_cast<unsigned char>(reason[cut]) & 0xC0) != 0x80) place = "…" + reason.substr(cut);
    }
    if (note && only_place) lv_label_set_text(note, place.c_str());
    else if (note) live(note, [this, r, reason] {
        const auto left = std::max<int64_t>(0, r.expires_at - os_.now()) / 1000;
        std::string out = left <= 60 ? std::to_string(left) + "s" : "Waiting";
        if (r.queued) out += "  ·  +" + std::to_string(r.queued) + " queued";
        return reason.empty() ? out : out + "  ·  " + reason;
    });
    actions(f.actions, buttons);
}

void Ui::reply(const Session& s) {
    const Reply& r = core_.reply;
    const bool ok = r.status == ReplyStatus::sent, waiting = r.status == ReplyStatus::sending;
    const auto f = frame(true, 1);
    auto c = card(f.main, ok ? p_green : waiting ? p_blue : p_red);
    agent_head(c, s, true);
    foot(c, ok || waiting ? r.label : r.status == ReplyStatus::refused ? r.reason + ". Check the Mac." : "Check the Mac. It may have gone through.",
         ok ? green : waiting ? blue : red);
    body(c, ok ? (r.choice == "mac" ? "Continue on the Mac" : "Decision sent") : waiting ? "Sending…"
            : r.status == ReplyStatus::refused ? "Not accepted" : "Not confirmed");
    actions(f.actions, {{waiting ? "Please wait" : "Done", ok ? green : plain,
                         waiting ? Action{} : Action([this] { core_.dismiss_reply(); back_to_pages(); })}});
}

void Ui::session() {
    const Session* found = core_.find(subject_);
    if (core_.reply.status != ReplyStatus::none && core_.reply.session == subject_) {
        Session gone;
        gone.provider = "claude"; gone.project = "Session";
        reply(found ? *found : gone);
        return;
    }
    if (!found) { view_ = View::pages; render_page(); return; }
    const Session& s = *found;
    if (s.request) { request(s); return; }
    std::vector<Button> buttons{{"Open on Mac", s.state == "finished" ? green : s.state == "awaiting_mac" ? orange : plain,
                                 [this, id = s.id] { core_.open_mac(id); }},
                                {"Activity", plain, [this, id = s.id] { filter_ = ""; open(View::activity, id); }}};
    const bool working = s.state == "working";
    const auto f = frame(true, 2);
    auto areas = split(f.main, working && !m_.compact ? 2 : 1);
    auto c = card(areas[0], state_palette(s), {}, [this, id = s.id] { open(View::options, id); });
    agent_head(c, s, true);
    std::string note = s.branch.empty() ? s.folder : s.branch;
    uint32_t color = plain;
    if (s.state == "denied") note = "The request did not run.";
    else if (s.state == "awaiting_mac") note = s.detail.empty() ? "Continue on your Mac." : s.detail;
    else if (working && !s.detail.empty()) note = s.detail;
    else if (s.tests == "passed") note = "The last test command succeeded.", color = green;
    else if (s.tests == "failed") note = "The last test command failed.", color = red;
    auto elapsed = [this, start = s.started_at] { return clock_text(os_.now() - start); };
    if (working && areas.size() == 1 && s.started_at != never)
        if (auto* l = foot(c, "", blue)) live(l, elapsed);
    foot(c, note, color);
    body(c, s.activity);
    if (areas.size() > 1) {
        auto t = card(areas[1], p_dark);
        head(t, ICON_SYNC, "This turn", blue);
        if (!s.branch.empty()) foot(t, s.branch, plain);
        if (s.started_at != never) number(t, elapsed, s.started_at + 3600000 < os_.now() ? "0:00:00" : "00:00", 124);
        else body(t, "In progress");
    }
    actions(f.actions, buttons);
}

void Ui::options() {
    const Session* s = core_.find(subject_);
    if (!s) { view_ = View::pages; render_page(); return; }
    std::vector<Button> buttons;
    buttons.push_back({"Open on Mac", plain, [this, id = s->id] { core_.open_mac(id); back_to_pages(); }});
    buttons.push_back({snoozed_until_ ? "Stop snooze" : "Snooze 10 min", plain, [this] {
        snoozed_until_ = snoozed_until_ ? 0 : os_.now() + 10 * 60000;
        back_to_pages();
    }});
    const auto f = frame(true, 2);
    auto c = card(f.main, state_palette(*s));
    agent_head(c, *s, false);
    foot(c, "Snooze hides reminders only", plain);
    body(c, s->project);
    actions(f.actions, buttons);
}

void Ui::activity_view() {
    // Filters: everything, each agent, then each project.
    std::vector<std::string> filters{""};
    for (auto& a : core_.activity)
        for (const auto& f : {"@" + a.provider, a.project})
            if (f != "@" && !f.empty() && std::find(filters.begin(), filters.end(), f) == filters.end()) filters.push_back(f);
    if (std::find(filters.begin(), filters.end(), filter_) == filters.end()) filter_ = "";
    const std::string label = filter_.empty() ? "Everything" : filter_ == "@codex" ? "Codex" : filter_ == "@claude" ? "Claude" : filter_;
    const auto f = frame(true, 2);
    auto* box_ = list(f.main);
    const int h = std::max(m_.touch, m_.px(108)), gap = m_.px(12);
    int y = 0;
    for (const auto& a : core_.activity) {
        if (!filter_.empty() && filter_ != a.project && filter_ != "@" + a.provider) continue;
        auto* o = box(box_, {0, y, f.main.w, h}, theme().tile, m_.px(26));
        const std::string line = a.time + "   " + (m_.compact ? "" : a.project + "   ") + a.text;
        const auto [font_, ok] = fit(line, Weight::label, f.main.w - m_.px(48), h, 38);
        const int lh = lv_font_get_line_height(font_);
        text(o, line, font_, plain, {m_.px(24), (h - lh) / 2, f.main.w - m_.px(48), lh});
        y += h + gap;
    }
    if (y == 0) text(box_, "Nothing yet", font(Weight::title, 58), theme().grey, {m_.px(24), m_.px(24), f.main.w - m_.px(48), m_.px(80)});
    actions(f.actions, {{"Show: " + label, plain, [this, filters] {
                             auto it = std::find(filters.begin(), filters.end(), filter_);
                             filter_ = it == filters.end() || it + 1 == filters.end() ? filters[0] : *(it + 1);
                             scroll_ = 0;
                             if (list_) lv_obj_scroll_to_y(list_, 0, LV_ANIM_OFF);
                             dirty_ = true;
                         }},
                        {"Clear", plain, core_.activity.empty() ? Action{} : Action([this] {
                             confirm_text_ = "Clear activity?"; confirm_label_ = "Clear";
                             confirm_action_ = [this] { core_.clear_history(); };
                             confirm_return_ = View::activity;
                             view_ = View::confirm; dirty_ = true;
                         })}});
}

void Ui::session_list() {
    const auto f = frame(true, 0);
    auto* box_ = list(f.main);
    const int gap = m_.px(18), cols = std::max(1, f.main.w / m_.px(560)), w = (f.main.w - (cols - 1) * gap) / cols;
    const int h = std::max(m_.touch * 3 / 2, m_.px(190));
    int i = 0;
    for (const auto& s : core_.sessions) {
        Button b{s.project + "\n" + s.activity, s.request ? orange : plain, [this, id = s.id] { open(View::session, id); }};
        button(box_, {(i % cols) * (w + gap), (i / cols) * (h + gap), w, h}, b);
        ++i;
    }
    if (i == 0) text(box_, "No active sessions", font(Weight::title, 58), theme().grey, {m_.px(24), m_.px(24), f.main.w - m_.px(48), m_.px(80)});
}

void Ui::offline() {
    std::string note = "Agent updates are paused. Work continues on the Mac.";
    if (core_.last_sync >= 0) note = "Last sync " + std::to_string((os_.now() - core_.last_sync) / 60000) + " min ago. " + note;
    message(p_brown, ICON_WARN, core_.ever_online ? "Connection lost" : "Not connected", orange, "Mac offline", note,
            {{"Retry", orange, [this] { if (os_.retry) os_.retry(); }}, {"Show clock", plain, [this] { clock_only_ = true; dirty_ = true; }}}, true);
}

// ---------------------------------------------------------------- Widgets

void Ui::start_action(const Widget& w, const WidgetAction& a, const std::string& item) {
    if (a.confirm.empty()) {
        core_.act(w.id, a.id, item, os_.now());
        dirty_ = true;
        return;
    }
    confirm_text_ = a.confirm;
    confirm_label_ = a.label;
    confirm_return_ = View::widget;
    confirm_action_ = [this, id = w.id, action = a.id, item] { core_.act(id, action, item, os_.now()); };
    subject_ = w.id;
    view_ = View::confirm;
    dirty_ = true;
}

void Ui::confirm_view() {
    message(p_red, ICON_QUESTION, "Please confirm", red, confirm_text_, "",
            {{"Cancel", plain, [this] { open(confirm_return_, subject_); }},
             {confirm_label_, red, [this] { auto a = confirm_action_; open(confirm_return_, subject_); if (a) a(); }, true}}, false);
}

void Ui::widget_view() {
    const Widget* w = core_.widget(subject_);
    if (!w) { view_ = View::pages; render_page(); return; }
    const bool usable = w->status == "live" || w->status == "sample";
    std::vector<Button> buttons;
    for (const auto& a : w->actions) {
        const uint32_t color = a.style == "primary" ? accent(w->color) : a.style == "danger" ? red : plain;
        const std::string label = a.style == "minus" ? ICON_MINUS : a.style == "plus" ? ICON_PLUS : a.label;
        buttons.push_back({label, color, usable && !core_.action.waiting ? Action([this, id = w->id, a] {
            if (auto* now = core_.widget(id)) start_action(*now, a);
        }) : Action{}, a.style == "danger"});
    }
    const bool danger = std::any_of(buttons.begin(), buttons.end(), [](const Button& b) { return b.apart; });
    const auto f = frame(true, static_cast<int>(buttons.size()), danger);
    // On small panels the list replaces the summary, which was on the tile already.
    const bool has_list = !w->items.empty(), has_art = !w->art.empty() && !m_.compact;
    std::vector<Rect> areas = split(f.main, 1 + (has_list || has_art ? 1 : 0));
    size_t at = 0;
    if (has_art && !has_list && areas.size() > 1) {
        auto c = card(areas[at++], colour_palette(w->color));
        art(c, *w);
    }
    if (!has_list || areas.size() > 1) {
        auto c = card(areas[at++], usable ? colour_palette(w->color) : p_dark);
        head(c, icon(w->icon), w->title, usable ? accent(w->color) : orange);
        foot(c, core_.action.waiting ? "Waiting for the Mac" : w->status == "sample" ? "Sample data" : w->status == "stale" ? "Not up to date" : w->detail, plain);
        if (w->progress >= 0) bar(c, w->progress, accent(w->color));
        body(c, w->value.empty() ? w->title : w->value);
    }
    if (has_list) {
        const Rect r = areas[at];
        auto* box_ = list(r);
        const bool checks = w->kind == "list";
        const int h = std::max(m_.touch, m_.px(108)), gap = m_.px(14);
        int y = 0;
        for (const auto& i : w->items) {
            Button b{(i.done ? ICON_CHECK "  " : "") + i.text, i.done ? green : plain, {}};
            if (checks && usable) b.action = [this, id = w->id, item = i.id] { core_.act(id, "toggle_item", item, os_.now()); dirty_ = true; };
            auto* o = button(box_, {0, y, r.w, h}, b);
            if (!checks) lv_obj_set_style_opa(o, LV_OPA_COVER, 0);
            y += h + gap;
        }
    }
    actions(f.actions, buttons);
}

void Ui::focus_view() {
    const bool running = core_.focus.started_at >= 0;
    const auto f = frame(true, 2);
    const Widget* tasks = core_.widget("tasks");
    std::string current;
    if (tasks) for (auto& i : tasks->items) if (!i.done) { current = i.text; break; }
    auto areas = split(f.main, m_.compact || current.empty() ? 1 : 2);
    auto c = card(areas[0], p_purple);
    head(c, ICON_TIMER, core_.focus.left(os_.now()) == 0 ? "Focus complete" : "Focus session", purple);
    bar(c, static_cast<double>(core_.focus.left(os_.now())) / static_cast<double>(core_.focus.length), purple);
    number(c, [this] { return clock_text(core_.focus.left(os_.now()) + 999); }, "00:00", 150);
    if (areas.size() > 1) {
        auto t = card(areas[1], p_dark, [this] { open(View::widget, "tasks"); });
        head(t, ICON_TASKS, "Current task", plain);
        body(t, current);
    }
    actions(f.actions, {{running ? ICON_PAUSE "  Pause" : ICON_PLAY "  Start", purple, [this, running] {
                             core_.focus_action(running ? Core::FocusAction::pause : Core::FocusAction::start, os_.now());
                             dirty_ = true;
                         }},
                        {"Reset", plain, [this] { core_.focus_action(Core::FocusAction::reset, os_.now()); dirty_ = true; }}});
}

// ---------------------------------------------------------------- Clock and device

void Ui::ambient() {
    const int edge = m_.px(20);
    auto c = card({edge, edge, m_.width - 2 * edge, m_.height - edge - m_.px(45)}, p_purple, [this] {
        if (clock_only_) { clock_only_ = false; dirty_ = true; } else back_to_pages();
    });
    lv_obj_set_style_clip_corner(c.obj, true, 0);
    lv_obj_set_style_bg_color(c.obj, lv_color_hex(0x1B2A4A), 0);
    lv_obj_set_style_bg_grad_color(c.obj, lv_color_hex(0xB9745F), 0);
    const int w = m_.width - 2 * edge, h = m_.height - edge - m_.px(45), sun = std::min(w, h) / 3;
    box(c.obj, {w * 3 / 4, h / 6, sun, sun}, 0xFFE3A3, LV_RADIUS_CIRCLE);
    const int hill = std::max(w, h) * 5 / 4;
    box(c.obj, {w / 3, h * 2 / 3, hill, hill}, 0x4B3D63, LV_RADIUS_CIRCLE);
    box(c.obj, {-w / 2, h * 3 / 4, hill, hill}, 0x232B49, LV_RADIUS_CIRCLE);
    const int waiting = core_.online && core_.settings.alerts && !snoozed_until_ ? core_.waiting() : 0;
    const Widget* weather = core_.widget("weather");
    if (waiting && !sleeping_view_)
        row(c, {{(waiting > 1 ? std::to_string(waiting) + " requests waiting  " : std::string("Request waiting  ")) + ICON_RIGHT, orange, [this] { open(View::sessions); }}});
    else if (weather && weather->status == "live") foot(c, weather->value + "  " + weather->detail, 0xF5F5F7);
    const auto* df = font(Weight::label, 42);
    auto date = os_.time("%A, %d %B");
    if (text_width(date.c_str(), static_cast<uint32_t>(date.size()), df) > c.w) date = os_.time("%a, %d %b");
    c.bottom -= lv_font_get_line_height(df);
    text(c.obj, date, df, 0xF5F5F7, {c.x, c.bottom, c.w, lv_font_get_line_height(df)});
    const auto [f, ok] = fit("00:00", Weight::title, c.w, c.bottom - c.top, 180);
    const int line = lv_font_get_line_height(f);
    live(text(c.obj, clock(), f, 0xF5F5F7, {c.x, c.top + std::max(0, (c.bottom - c.top - line) / 2), c.w, line}), [this] { return clock(); });
}

void Ui::controls() {
    // Measure first: frame() draws the back button, so call it once.
    const bool small = m_.compact || (m_.shape == Shape::tall && m_.height < m_.px(1100));
    const auto f = frame(true, small ? 4 : 2);
    auto change = [this](int by) {
        auto s = core_.settings;
        s.brightness = std::clamp(s.brightness + by, 25, 100);
        core_.change_settings(s);
        dirty_ = true;
    };
    std::vector<Button> steps{{ICON_MINUS, plain, [change] { change(-25); }}, {ICON_PLUS, plain, [change] { change(25); }}};
    auto toggle_alerts = [this] { auto s = core_.settings; s.alerts = !s.alerts; core_.change_settings(s); dirty_ = true; };
    std::vector<Button> buttons;
    if (small) buttons = steps;
    buttons.push_back({core_.settings.alerts ? "Alerts on" : "Alerts off", core_.settings.alerts ? purple : plain, toggle_alerts});
    buttons.push_back({"Device", plain, [this] { open(View::device); }});
    auto areas = split(f.main, small ? 1 : 2);
    auto c = card(areas[0], p_dark);
    head(c, ICON_SUN, "Brightness", orange);
    if (!small) row(c, steps);
    bar(c, core_.settings.brightness / 100.0, orange);
    body(c, std::to_string(core_.settings.brightness) + "%");
    if (areas.size() > 1) {
        auto t = card(areas[1], core_.online ? p_green : p_brown);
        head(t, ICON_WIFI, "Companion", core_.online ? green : orange);
        foot(t, core_.device.network.empty() ? core_.device.name : core_.device.network, plain);
        body(t, demo_ ? "Demo" : core_.online ? "Connected" : "Offline");
    }
    actions(f.actions, buttons);
}

void Ui::device_view() {
    const auto& d = core_.device;
    std::string note = d.board + ", " + std::to_string(m_.width) + " x " + std::to_string(m_.height);
    if (!d.address.empty()) note += "\n" + d.address;
    if (d.free_memory >= 0) note += "\n" + std::to_string(d.free_memory / 1024) + " KB free";
    std::vector<Button> buttons{{core_.settings.light ? "Dark theme" : "Light theme", plain, [this] {
        auto s = core_.settings; s.light = !s.light; core_.change_settings(s); dirty_ = true;
    }}};
    if (os_.factory_reset)
        buttons.push_back({"Erase", plain, [this] {
            confirm_text_ = "Erase pairing and settings?"; confirm_label_ = "Erase";
            confirm_action_ = os_.factory_reset; confirm_return_ = View::device;
            view_ = View::confirm; dirty_ = true;
        }, true});
    const auto f = frame(true, static_cast<int>(buttons.size()));
    auto c = card(f.main, p_dark);
    head(c, d.low_memory ? ICON_WARN : ICON_COG, d.low_memory ? "Memory is low" : d.name, d.low_memory ? orange : purple);
    const auto* nf = font(Weight::text, m_.compact ? 32 : 36);
    const int h = measure(note, nf, c.w);
    c.bottom -= std::min(h, (c.bottom - c.top) * 2 / 3);
    text(c.obj, note, nf, theme().grey, {c.x, c.bottom, c.w, std::min(h, (c.bottom - c.top) * 2 / 1)});
    body(c, "Version " + d.firmware, Weight::title, plain, 58);
    actions(f.actions, buttons);
}

void Ui::system_view() {
    const auto& d = core_.device;
    switch (d.mode) {
        case Mode::setup:
            message(p_purple, ICON_USB, "Set up Deskbar", purple, "Connect to your Mac",
                    d.note.empty() ? "Plug in USB, then choose Add display in Deskbar on your Mac." : d.note, {}, false);
            break;
        case Mode::pairing: {
            auto done = [this](bool yes) { return [this, yes] { if (os_.confirm_pairing) os_.confirm_pairing(yes); dirty_ = true; }; };
            message(p_blue, ICON_LOCK, "Check this code", blue, d.code, "Continue only if your Mac shows the same code.",
                    {{"Cancel", plain, done(false)}, {"Codes match", blue, done(true), true}}, false);
            break;
        }
        case Mode::updating: {
            const auto f = frame(false, 0);
            auto c = card(f.main, p_blue);
            head(c, ICON_DOWNLOAD, "Updating", blue);
            foot(c, "Keep the display plugged in", plain);
            bar(c, d.progress / 100.0, blue);
            body(c, std::to_string(d.progress) + "%");
            break;
        }
        case Mode::recovery:
            message(p_red, ICON_WARN, "Recovery", red, "Update did not start", d.note.empty() ? "The previous version was restored." : d.note,
                    {{"Continue", plain, [this] { core_.device.mode = Mode::normal; dirty_ = true; }}}, false);
            break;
        case Mode::normal: break;
    }
}

}  // namespace deskbar
