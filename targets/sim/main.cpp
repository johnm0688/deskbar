// Desktop simulator. Window and headless runs share the same rendering and touch path.
#include <SDL.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <chrono>
#include <cstdlib>
#include <ctime>
#include <deque>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <sstream>
#include <utility>

#include "demo.hpp"
#include "memory.hpp"
#include "profiles.hpp"
#include "ui.hpp"

using namespace deskbar;
static int W = 1920, H = 480;
static std::vector<uint32_t> frame, canvas;
static bool presented = false, pressed = false;
static lv_point_t pointer{0, 0};

// Counts from the start, like a display that has just been switched on.
static int64_t now_ms() {
    static const auto start = std::chrono::steady_clock::now();
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count();
}

// Faults for testing: late, repeated or dropped connections.
static int fault_delay = 0, fault_drop = 0;
static bool fault_repeat = false;

class Link {
public:
    explicit Link(std::string path) : path_(std::move(path)) {}
    ~Link() { drop(); }
    bool open() const { return fd_ >= 0; }
    void retry() { next_ = 0; }
    void drop() { if (fd_ >= 0) close(fd_); fd_ = -1; buffer_.clear(); late_.clear(); }
    void send(const std::string& line) {
        if (fd_ >= 0 && ::write(fd_, line.data(), line.size()) != static_cast<ssize_t>(line.size())) drop();
    }
    // Returns true when anything changed.
    bool poll(Core& core) {
        bool changed = false;
        if (fd_ < 0) {
            if (now_ms() < next_) return false;
            next_ = now_ms() + delay_;
            delay_ = std::min<int64_t>(delay_ * 2, 5000);
            sockaddr_un address{};
            address.sun_family = AF_UNIX;
            if (path_.size() >= sizeof address.sun_path) return false;
            std::copy(path_.begin(), path_.end(), address.sun_path);
            fd_ = socket(AF_UNIX, SOCK_STREAM, 0);
            int on = 1;
#ifdef SO_NOSIGPIPE
            setsockopt(fd_, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#else
            (void)on;
#endif
            if (connect(fd_, reinterpret_cast<sockaddr*>(&address), sizeof address) != 0) { drop(); return false; }
            fcntl(fd_, F_SETFL, O_NONBLOCK);
            core.connected();
            dropped_ = now_ms();
        }
        if (fault_drop && now_ms() - dropped_ > fault_drop * 1000) drop();
        char chunk[16384];
        while (fd_ >= 0) {
            const auto n = ::read(fd_, chunk, sizeof chunk);
            if (n < 0 && (errno == EAGAIN || errno == EINTR)) break;
            if (n <= 0) { drop(); break; }
            buffer_.append(chunk, static_cast<size_t>(n));
            size_t end;
            while ((end = buffer_.find('\n')) != std::string::npos) {
                for (int i = 0; i < (fault_repeat ? 2 : 1); ++i) late_.push_back({now_ms() + fault_delay, buffer_.substr(0, end)});
                buffer_.erase(0, end + 1);
            }
            if (buffer_.size() > Core::max_frame) drop();
        }
        while (fd_ >= 0 && !late_.empty() && late_.front().first <= now_ms()) {
            const auto line = std::move(late_.front().second);
            late_.pop_front();
            if (!core.receive(line, now_ms())) { drop(); break; }
            delay_ = 500;
            changed |= std::exchange(core.changed, false);
        }
        if (fd_ < 0) { core.disconnected(now_ms()); changed = true; }
        return changed;
    }

private:
    std::string path_, buffer_;
    int fd_ = -1;
    int64_t next_ = 0, delay_ = 500, dropped_ = 0;
    std::deque<std::pair<int64_t, std::string>> late_;
};

static FontData load_font(const std::string& dir, const char* name) {
    static std::vector<std::string> files;
    files.reserve(8);  // LVGL keeps pointers to this data.
    std::ifstream in(dir + "/" + name, std::ios::binary);
    files.emplace_back((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    if (files.back().empty()) { std::cerr << "Missing font: " << dir << "/" << name << "\n"; std::exit(1); }
    return {reinterpret_cast<const uint8_t*>(files.back().data()), files.back().size()};
}

static bool save_bmp(const std::string& path) {
    auto* s = SDL_CreateRGBSurfaceWithFormatFrom(canvas.data(), W, H, 32, W * 4, SDL_PIXELFORMAT_XRGB8888);
    const bool ok = s && SDL_SaveBMP(s, path.c_str()) == 0;
    SDL_FreeSurface(s);
    return ok;
}

static void each_label(lv_obj_t* o, const std::function<void(lv_obj_t*, const std::string&)>& f) {
    if (lv_obj_check_type(o, &lv_label_class)) f(o, lv_label_get_text(o));
    for (uint32_t i = 0; i < lv_obj_get_child_count(o); ++i) each_label(lv_obj_get_child(o, static_cast<int32_t>(i)), f);
}

// Finds controls that are too small, off screen or overlapping, and text that had to be cut.
static int check_layout(const Metrics& m) {
    struct Control { lv_obj_t* o; lv_area_t a; };
    std::vector<Control> controls;
    int problems = 0;
    auto report = [&](const char* what, const lv_area_t& a, const std::string& text) {
        ++problems;
        std::cout << "  " << what << " at " << a.x1 << "," << a.y1 << " size " << lv_area_get_width(&a) << "x" << lv_area_get_height(&a) << " " << text << "\n";
    };
    std::function<void(lv_obj_t*, bool)> visit = [&](lv_obj_t* o, bool scrolled) {
        lv_area_t a;
        lv_obj_get_coords(o, &a);
        std::string text;
        each_label(o, [&](lv_obj_t*, const std::string& s) { if (text.empty()) text = "\"" + s + "\""; });
        if (o != lv_screen_active() && lv_obj_is_clickable(o)) {
            if (std::min(lv_area_get_width(&a), lv_area_get_height(&a)) < m.touch - 1) report("Control too small", a, text);
            if (!scrolled) for (auto& c : controls) {
                lv_area_t both;
                bool nested = false;
                for (auto* p = lv_obj_get_parent(o); p; p = lv_obj_get_parent(p)) nested |= p == c.o;
                both = {std::max(a.x1, c.a.x1), std::max(a.y1, c.a.y1), std::min(a.x2, c.a.x2), std::min(a.y2, c.a.y2)};
                if (!nested && both.x1 <= both.x2 && both.y1 <= both.y2) report("Overlapping controls", both, text);
            }
            if (!scrolled) controls.push_back({o, a});
        }
        if (lv_obj_check_type(o, &lv_label_class)) {
            lv_point_t size;
            const std::string s = lv_label_get_text(o);
            const auto* f = lv_obj_get_style_text_font(o, LV_PART_MAIN);
            lv_text_get_size(&size, s.c_str(), f, 0, 0, lv_area_get_width(&a), LV_TEXT_FLAG_NONE);
            const bool cut = size.y > lv_area_get_height(&a) + 1 || size.x > lv_area_get_width(&a) + 1;
            if (cut && lv_obj_get_user_data(o) != &may_shorten) report("Text cut", a, "\"" + s + "\"");
            // Words must not be split, and text must not sit on other text.
            if (!cut && lv_obj_get_user_data(o) != &may_shorten && f->line_height && s.find("--") == std::string::npos) {
                if (breaks_word(s, f, lv_area_get_width(&a) + 1)) report("Word split", a, "\"" + s + "\"");
            }
            for (uint32_t i = 0; !s.empty() && i < lv_obj_get_child_count(lv_obj_get_parent(o)); ++i) {
                auto* other = lv_obj_get_child(lv_obj_get_parent(o), static_cast<int32_t>(i));
                if (other == o) break;
                if (lv_obj_check_type(other, &lv_label_class) && !lv_label_get_text(other)[0]) continue;
                lv_area_t b;
                lv_obj_get_coords(other, &b);
                const bool controls = lv_obj_check_type(other, &lv_label_class) || lv_obj_is_clickable(other);
                if (controls && std::min(a.x2, b.x2) > std::max(a.x1, b.x1) + 1 && std::min(a.y2, b.y2) > std::max(a.y1, b.y1) + 3)
                    report("Text overlaps", a, "\"" + s + "\"");
            }
            if (!scrolled && (a.x1 < 0 || a.y1 < 0 || a.x2 >= W || a.y2 >= H)) report("Text off screen", a, "\"" + s + "\"");
        }
        const bool list = o != lv_screen_active() && lv_obj_is_scrollable(o);
        for (uint32_t i = 0; i < lv_obj_get_child_count(o); ++i) visit(lv_obj_get_child(o, static_cast<int32_t>(i)), scrolled || list);
    };
    lv_obj_update_layout(lv_screen_active());
    visit(lv_screen_active(), false);
    return problems;
}

int main(int argc, char** argv) {
    bool demo = false, headless = false, physical = false;
    std::string fixed_clock;
    std::deque<std::string> replay;
    double scale = 0;
    int dpi = 225;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--demo") demo = true;
        else if (a == "--headless") headless = true;
        else if (a == "--physical") physical = true;
        else if (a == "--repeat") fault_repeat = true;
        else if (a == "--delay" && i + 1 < argc) fault_delay = std::atoi(argv[++i]);
        else if (a == "--drop" && i + 1 < argc) fault_drop = std::atoi(argv[++i]);
        else if (a == "--memory" && i + 1 < argc) memory_limit = static_cast<size_t>(std::atoi(argv[++i])) * 1024;
        else if (a == "--replay" && i + 1 < argc) {
            std::ifstream in(argv[++i]);
            for (std::string line; std::getline(in, line);) if (!line.empty()) replay.push_back(line);
            if (replay.empty()) { std::cerr << "Nothing to replay.\n"; return 2; }
        }
        else if (a == "--clock" && i + 1 < argc) fixed_clock = argv[++i];
        else if (a == "--scale" && i + 1 < argc) scale = std::atof(argv[++i]);
        else if (a == "--dpi" && i + 1 < argc) dpi = std::atoi(argv[++i]);
        else if (a == "--size" && i + 1 < argc && std::sscanf(argv[i + 1], "%dx%d", &W, &H) == 2) ++i;
        else if (a == "--profile" && i + 1 < argc) {
            const std::string id = argv[++i];
            auto p = std::find_if(profiles.begin(), profiles.end(), [&](const Profile& p) { return p.id == id; });
            if (p == profiles.end()) { std::cerr << "Unknown profile. Try --list.\n"; return 2; }
            W = p->width; H = p->height; dpi = p->dpi;
        }
        else if (a == "--list") {
            for (auto& p : profiles) std::cout << p.id << "\t" << p.width << "x" << p.height << "\t" << p.dpi << " dpi\t" << p.name << "\n";
            return 0;
        }
        else {
            std::cout << "deskbar-sim [--demo] [--profile ID | --size WxH --dpi N] [--list] [--scale 0.5 | --physical] [--clock HH:MM] [--headless]\n"
                         "Testing: [--replay FILE] [--delay MS] [--repeat] [--drop SECONDS] [--memory KB]\n"
                         "In demo mode the left and right arrow keys step through every screen. R restarts, D disconnects.\n";
            return a == "--help" ? 0 : 2;
        }
    }

    if (!supported(W, H, dpi)) {
        std::cerr << "This panel is too small. Deskbar needs at least 52 x 70 mm, with 400 pixels on the short side.\n";
        return 2;
    }
    frame.resize(static_cast<size_t>(W) * static_cast<size_t>(H));
    canvas.resize(frame.size());

    lv_init();
    lv_tick_set_cb([]() -> uint32_t { return static_cast<uint32_t>(now_ms()); });
    auto* display = lv_display_create(W, H);
    lv_display_set_color_format(display, LV_COLOR_FORMAT_XRGB8888);
    lv_display_set_buffers(display, frame.data(), nullptr, frame.size() * 4, LV_DISPLAY_RENDER_MODE_DIRECT);
    lv_display_set_flush_cb(display, [](lv_display_t* d, const lv_area_t*, uint8_t*) {
        if (lv_display_flush_is_last(d)) { canvas = frame; presented = false; }
        lv_display_flush_ready(d);
    });
    auto* touch = lv_indev_create();
    lv_indev_set_type(touch, LV_INDEV_TYPE_POINTER);
    lv_indev_set_read_cb(touch, [](lv_indev_t*, lv_indev_data_t* data) {
        data->point = pointer;
        data->state = pressed ? LV_INDEV_STATE_PRESSED : LV_INDEV_STATE_RELEASED;
    });

    std::string fonts = DESKBAR_FONTS;
    if (char* base = SDL_GetBasePath()) {
        for (const char* relative : {"../Resources/fonts", "fonts"})
            if (std::filesystem::exists(std::string(base) + relative)) { fonts = std::string(base) + relative; break; }
        SDL_free(base);
    }
    const FontSet f{load_font(fonts, "text.ttf"), load_font(fonts, "label.ttf"), load_font(fonts, "title.ttf"),
                    load_font(fonts, "mono.ttf"), load_font(fonts, "icons.ttf")};

    const char* custom = std::getenv("DESKBAR_DIR");
    const char* home = std::getenv("HOME");
    const std::string dir = custom && *custom ? custom : std::string(home ? home : "") + "/Library/Application Support/Deskbar";
    Core core;
    Link link(dir + "/display.sock");
    Demo fake;
    std::vector<std::string> inbox;
    Platform os;
    os.now = now_ms;
    os.time = [&](const char* format) -> std::string {
        std::time_t t = std::time(nullptr);
        std::tm local = *std::localtime(&t);
        if (fixed_clock.size() == 5) {  // Also fixes the date, so pictures can be compared.
            local = {};
            local.tm_year = 126; local.tm_mon = 6; local.tm_mday = 22; local.tm_wday = 3;
            local.tm_hour = std::atoi(fixed_clock.c_str());
            local.tm_min = std::atoi(fixed_clock.c_str() + 3);
        }
        char out[64];
        return std::string(out, std::strftime(out, sizeof out, format, &local));
    };
    core.wall_ms = [] { using namespace std::chrono; return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count(); };
    if (!demo)
        for (const char* key : {"layout", "settings", "focus"}) {
            std::ifstream in(dir + "/simulator-" + key + ".json");
            core.restore(key, {std::istreambuf_iterator<char>(in), {}});
        }
    int screen_number = 1;
    Ui* ui = nullptr;
    auto show = [&](int n) { screen_number = n; inbox.clear(); fake.show(n, core, *ui, now_ms()); };
    os.retry = [&] { if (demo) show(1); else link.retry(); };
    os.confirm_pairing = [&](bool) { core.device.mode = Mode::normal; };
    os.factory_reset = [&] { core.layout = Layout::standard(); core.change_settings({}); };
    auto restart = [&] {  // Like pressing the reset button: only what was saved survives.
        link.drop();
        SDL_Quit();
        execvp(argv[0], argv);
        std::exit(1);
    };
    Ui view(core, os, f, W, H, dpi, demo);
    ui = &view;
    if (demo) show(1);
    else core.save = [&](const std::string& key, const std::string& value) {
        std::ofstream(dir + "/simulator-" + key + ".json") << value;
    };

    SDL_Window* window = nullptr;
    SDL_Renderer* renderer = nullptr;
    SDL_Texture* texture = nullptr;
    if (!headless) {
        SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "best");
        SDL_SetHint(SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH, "0");
        if (SDL_Init(SDL_INIT_VIDEO) != 0) { std::cerr << SDL_GetError() << "\n"; return 1; }
        if (float pixels = 0; physical && SDL_GetDisplayDPI(0, &pixels, nullptr, nullptr) == 0 && pixels > 0) scale = pixels / dpi;
        if (scale <= 0) {
            SDL_Rect area{0, 0, W, H};
            SDL_GetDisplayUsableBounds(0, &area);
            scale = std::min({1.0, area.w * 0.92 / W, area.h * 0.85 / H});
        }
        window = SDL_CreateWindow(demo ? "Deskbar demo (sample data)" : "Deskbar simulator", SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
                                  static_cast<int>(W * scale), static_cast<int>(H * scale), SDL_WINDOW_ALLOW_HIGHDPI | SDL_WINDOW_RESIZABLE);
        renderer = window ? SDL_CreateRenderer(window, -1, SDL_RENDERER_PRESENTVSYNC) : nullptr;
        if (!renderer) { std::cerr << SDL_GetError() << "\n"; return 1; }
        SDL_RenderSetLogicalSize(renderer, W, H);
        texture = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_XRGB8888, SDL_TEXTUREACCESS_STREAMING, W, H);
    }

    const bool replaying = !replay.empty();
    int64_t replay_at = 0, slowest = 0, spent = 0, frames = 0;
    auto step = [&] {
        if (demo) for (auto& line : fake.tick(now_ms())) inbox.push_back(line);
        else if (replaying) {
            if (!core.online && !core.ever_online) core.connected();
            if (now_ms() >= replay_at) {  // One message every tenth of a second, then pings to stay live.
                replay_at = now_ms() + 100;
                inbox.push_back(replay.empty() ? R"({"v":1,"type":"ping"})" : replay.front());
                if (!replay.empty()) replay.pop_front();
            }
        } else {
            if (link.poll(core)) view.invalidate();
        }
        if (!inbox.empty()) {
            auto lines = std::move(inbox);
            inbox.clear();
            for (auto& line : lines) core.receive(line, now_ms());
            view.invalidate();
        }
        const auto before = std::chrono::steady_clock::now();
        const bool was = presented;
        presented = true;
        view.update();
        lv_timer_handler();
        if (!presented) {
            const auto took = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - before).count();
            ++frames;
            spent += took;
            slowest = std::max<int64_t>(slowest, took);
        } else presented = was;
        auto lines = std::move(core.outbox);
        core.outbox.clear();
        for (auto& line : lines) {
            if (demo) for (auto& answer : fake.handle(line, now_ms())) inbox.push_back(answer);
            else link.send(line);
        }
    };
    auto run_for = [&](int ms) { for (auto end = now_ms() + ms; now_ms() < end;) { step(); usleep(4000); } };
    auto tap = [&](int x, int y) {
        pointer = {x, y};
        pressed = true; run_for(80);
        pressed = false; run_for(80);
    };

    if (headless) {
        run_for(200);
        std::string line;
        while (std::getline(std::cin, line)) {
            std::istringstream in(line);
            std::string command;
            in >> command;
            bool ok = true;
            if (command == "wait") { int ms = 0; in >> ms; run_for(ms); }
            else if (command == "tap") { int x = 0, y = 0; in >> x >> y; tap(x, y); }
            else if (command == "press" || command == "waitfor") {
                std::string text;
                std::getline(in >> std::ws, text);
                ok = false;
                for (auto end = now_ms() + 8000; !ok && now_ms() < end; run_for(40)) {
                    lv_area_t area{};
                    each_label(lv_screen_active(), [&](lv_obj_t* o, const std::string& s) {
                        if (!ok && s.find(text) != std::string::npos) { lv_obj_update_layout(o); lv_obj_get_coords(o, &area); ok = true; }
                    });
                    if (ok && command == "press") tap((area.x1 + area.x2) / 2, (area.y1 + area.y2) / 2);
                }
            }
            else if (command == "swipe") {
                std::string to;
                in >> to;
                const int d = to == "left" ? -1 : 1;
                pointer = {W / 2, H / 2}; pressed = true; run_for(40);
                for (int i = 0; i < 12; ++i) { pointer.x += d * std::max(8, W / 60); run_for(15); }
                pressed = false; run_for(80);
            }
            else if (command == "hold") { int x = 0, y = 0; in >> x >> y; pointer = {x, y}; pressed = true; run_for(700); pressed = false; run_for(80); }
            else if (command == "check") { run_for(60); ok = check_layout(view.metrics()) == 0; }
            else if (command == "screen") { int n = 1; in >> n; show(n); run_for(80); }
            else if (command == "shot") { std::string path; in >> path; run_for(120); ok = save_bmp(path); }
            else if (command == "text") each_label(lv_screen_active(), [](lv_obj_t*, const std::string& s) { std::cout << "  " << s << "\n"; });
            else if (command == "drop") link.drop();
            else if (command == "reset") { std::cout << "ok reset" << std::endl; restart(); }
            else if (command == "memory") std::cout << "  " << memory_used / 1024 << " KB used, " << memory_peak / 1024 << " KB at most\n";
            else if (command == "frames") {
                std::cout << "  " << frames << " frames, average " << (frames ? spent / frames : 0) / 1000.0 << " ms, slowest " << slowest / 1000.0 << " ms\n";
                frames = spent = slowest = 0;
            }
            else if (command == "quit") break;
            else ok = false;
            std::cout << (ok ? "ok " : "FAIL ") << line << std::endl;
            if (!ok) return 1;
        }
        return 0;
    }

    for (bool running = true; running;) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            if (e.type == SDL_QUIT) running = false;
            if (e.type == SDL_WINDOWEVENT) presented = false;
            if (e.type == SDL_MOUSEBUTTONDOWN && e.button.button == SDL_BUTTON_LEFT) { pointer = {e.button.x, e.button.y}; pressed = true; }
            if (e.type == SDL_MOUSEBUTTONUP && e.button.button == SDL_BUTTON_LEFT) { pointer = {e.button.x, e.button.y}; pressed = false; }
            if (e.type == SDL_MOUSEMOTION) pointer = {e.motion.x, e.motion.y};
            if (e.type == SDL_KEYDOWN && e.key.keysym.sym == SDLK_r) restart();
            if (e.type == SDL_KEYDOWN && !demo && e.key.keysym.sym == SDLK_d) link.drop();
            if (e.type == SDL_KEYDOWN && demo && e.key.keysym.sym == SDLK_RIGHT) show(screen_number % Demo::count + 1);
            if (e.type == SDL_KEYDOWN && demo && e.key.keysym.sym == SDLK_LEFT) show((screen_number + Demo::count - 2) % Demo::count + 1);
        }
        step();
        if (!presented) {
            presented = true;
            SDL_UpdateTexture(texture, nullptr, canvas.data(), W * 4);
            SDL_RenderClear(renderer);
            SDL_RenderCopy(renderer, texture, nullptr, nullptr);
            SDL_RenderPresent(renderer);
        }
        SDL_Delay(5);
    }
    SDL_Quit();
}
