#pragma once
#include <functional>
#include <lvgl.h>
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "core.hpp"

namespace deskbar {

enum class View { pages, session, options, activity, sessions, widget, focus, ambient, controls, device, confirm };
enum class Shape { bar, wide, tall };

struct Platform {
    std::function<int64_t()> now;                  // monotonic milliseconds
    std::function<std::string(const char*)> time;  // strftime format, local time
    std::function<void()> retry;
    std::function<void(int)> backlight;            // percent, optional
    std::function<void()> factory_reset;           // optional
    std::function<void(bool)> confirm_pairing;     // optional
};

// Labels carrying this user data are secondary and may end in dots. Layout checks reject any other cut text.
extern int may_shorten;
// True if some word is wider than w, so it would be split across lines.
bool breaks_word(const std::string& value, const lv_font_t* font, int w);
int text_width(const char* value, uint32_t length, const lv_font_t* font);

struct FontData { const uint8_t* data; size_t size; };
struct FontSet { FontData text, label, title, mono, icons; };

// Sizes for one panel. A unit is one pixel on the 8.8-inch 1920 x 480 design.
struct Metrics {
    int width, height, dpi;
    Shape shape;
    bool compact;
    float scale;
    int touch;  // smallest allowed control, in pixels
    static Metrics make(int width, int height, int dpi);
    int px(float units) const { return static_cast<int>(units * scale + 0.5f); }
};

class Ui {
public:
    Ui(Core& core, Platform platform, const FontSet& fonts, int width, int height, int dpi, bool demo);
    void open(View view, std::string subject = {});
    void open_page(int page);
    void invalidate() { dirty_ = true; }
    void update();  // Call often. Rebuilds only while nothing is being touched.
    const Metrics& metrics() const { return m_; }
    View view() const { return view_; }
    int page_count() const { return static_cast<int>(screens_.size()); }

private:
    using Action = std::function<void()>;
    struct Rect { int x, y, w, h; };
    struct Live { lv_obj_t* label; std::function<std::string()> value; std::string last; };
    enum class Weight { text, label, title, mono };
    struct Button { std::string text; uint32_t color; Action action; bool apart = false, disabled = false; };
    // A card fills from both ends. Whatever remains in the middle is for the main text.
    struct Card { lv_obj_t* obj; int x, w, top, bottom; };
    struct Slot { std::string widget; int span; int session = -1; };  // session: index for session cards
    void follow(int64_t now);
    struct Screen { int page; std::vector<Slot> slots; };

    void render();
    void plan_screens();
    void render_page();
    void session();
    void options();
    void activity_view();
    void session_list();
    void widget_view();
    void focus_view();
    void ambient();
    void controls();
    void device_view();
    void confirm_view();
    void system_view();
    void request(const Session& s);
    void reply(const Session& s);
    void offline();
    void message(int palette, const char* icon, const std::string& head, uint32_t color, const std::string& body,
                 const std::string& note, std::vector<Button> buttons, bool with_back);

    void tile(const Slot& slot, Rect r);
    void session_tile(const Session& s, Rect r);
    void widget_tile(const std::string& id, Rect r);

    // Splits the screen into a main area and an action area to suit the shape.
    struct Frame { Rect main, actions; };
    Frame frame(bool back, int buttons, bool wide_actions = false);
    void actions(Rect r, std::vector<Button> buttons);
    std::vector<Rect> split(Rect r, int n) const;  // side by side, or stacked on tall screens

    Card card(Rect r, int palette, Action action = {}, Action hold = {});
    void head(Card& c, const char* icon, const std::string& text, uint32_t color);
    void agent_head(Card& c, const Session& s, bool project);
    lv_obj_t* foot(Card& c, const std::string& text, uint32_t color);
    bool body(Card& c, const std::string& text, Weight weight = Weight::title, uint32_t color = 0, int max_units = 78);
    void number(Card& c, std::function<std::string()> value, const std::string& widest, int max_units);
    void bar(Card& c, double fraction, uint32_t color);
    void row(Card& c, std::vector<Button> buttons);
    void art(Card& c, const Widget& w);
    lv_obj_t* list(Rect r);
    lv_obj_t* button(lv_obj_t* parent, Rect r, const Button& b);
    lv_obj_t* text(lv_obj_t* parent, const std::string& value, const lv_font_t* font, uint32_t color, Rect r, bool centre = false);
    lv_obj_t* box(lv_obj_t* parent, Rect r, uint32_t color, int radius);
    void live(lv_obj_t* label, std::function<std::string()> value);
    void on_click(lv_obj_t* o, Action click, Action hold = {});
    const lv_font_t* font(Weight weight, float units);
    std::pair<const lv_font_t*, bool> fit(const std::string& value, Weight weight, int w, int h, int max_units);
    int measure(const std::string& value, const lv_font_t* f, int w) const;

    void choose(const Session& s, const std::string& choice, const std::string& label);
    void start_action(const Widget& w, const WidgetAction& a, const std::string& item = {});
    void swipe(int direction);
    void back_to_pages() { open(View::pages); }
    std::string clock() const;
    int minute_of_day() const;
    void apply_brightness();
    uint32_t accent(const std::string& name) const;
    uint32_t tone(uint32_t colour) const;  // adjusts accents for the light theme

    Core& core_;
    Platform os_;
    FontSet font_data_;
    Metrics m_;
    bool demo_, dirty_ = true;
    std::map<std::pair<int, int>, lv_font_t*> fonts_;  // weight, pixels
    View view_ = View::pages, confirm_return_ = View::pages;
    int64_t used_ = -60000;    // when someone last touched it
    bool followed_ = false;   // the Mac chose what is showing
    std::string subject_, confirm_text_, confirm_label_, shown_request_, filter_;
    Action confirm_action_;
    int64_t shown_at_ = 0, last_touch_ = 0, snoozed_until_ = 0;
    int screen_index_ = 0, applied_brightness_ = -1, last_waiting_ = 0;
    int32_t scroll_ = 0;
    bool clock_only_ = false, asleep_ = false, sleeping_view_ = false;
    std::vector<Screen> screens_;
    lv_obj_t *root_ = nullptr, *shade_ = nullptr, *list_ = nullptr;
    std::optional<Button> back_;  // waiting for the action grid
    std::vector<Live> live_;
    std::vector<lv_image_dsc_t*> images_;
};

}  // namespace deskbar
