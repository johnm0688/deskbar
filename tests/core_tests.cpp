#include <algorithm>
#include <vector>
#include "core.hpp"
#include "pairing.hpp"
#include "panel.hpp"

#include <cstdio>
#include <cstdlib>

using namespace deskbar;
#define CHECK(x) do { if (!(x)) { std::printf("FAILED line %d: %s\n", __LINE__, #x); std::exit(1); } } while (0)

static std::string snapshot(const char* id = "r1", bool allow = true) {
    return std::string(R"({"v":1,"type":"snapshot","total":1,"sessions":[{"id":"s1","project":"App","state":"awaiting_decision","elapsed_ms":500,"request":{"id":")") +
           id + R"(","kind":"approval","title":"Run?","body":"npm test","expires_ms":5000,"can_allow":)" + (allow ? "true" : "false") + "}}]}";
}

int main() {
    {   // One decision, one receipt.
        Core c;
        CHECK(c.receive(snapshot(), 1000));
        CHECK(c.online && c.sessions[0].started_at == 500);
        CHECK(c.choose("s1", "r1", "allow", "Allow", 1100));
        CHECK(!c.choose("s1", "r1", "deny", "Deny", 1101));
        c.receive(R"({"v":1,"type":"receipt","request":"other","accepted":true})", 1150);
        CHECK(c.reply.status == ReplyStatus::sending);
        c.receive(R"({"v":1,"type":"receipt","request":"r1","accepted":true})", 1200);
        CHECK(c.reply.status == ReplyStatus::sent);
    }
    {   // Not permitted, stale ID, expired.
        Core c;
        c.receive(snapshot("r1", false), 1000);
        CHECK(!c.choose("s1", "r1", "allow", "", 1100));
        CHECK(!c.choose("s1", "old", "deny", "", 1100));
        CHECK(!c.choose("s1", "r1", "option:0", "", 1100));
        c.receive(R"({"v":1,"type":"ping"})", 5900);
        CHECK(!c.choose("s1", "r1", "deny", "", 6000));
        CHECK(c.tick(6000) && !c.sessions[0].request && c.sessions[0].state == "awaiting_mac");
    }
    {   // Losing the connection blocks decisions until a new snapshot arrives.
        Core c;
        c.receive(snapshot(), 1000);
        CHECK(!c.choose("s1", "r1", "deny", "", 1000 + Core::stale_ms + 1));
        CHECK(c.tick(1000 + Core::stale_ms + 1) && !c.online);
        c.receive(R"({"v":1,"type":"ping"})", 4600);
        CHECK(!c.online);
        c.receive(snapshot("r2"), 4700);
        CHECK(c.choose("s1", "r2", "deny", "", 4800));
        c.disconnected(4900);
        CHECK(c.reply.status == ReplyStatus::unconfirmed);
    }
    {   // No receipt.
        Core c;
        c.receive(snapshot(), 1000);
        c.choose("s1", "r1", "deny", "", 1000);
        CHECK(c.tick(1000 + Core::receipt_ms + 1) && c.reply.status == ReplyStatus::unconfirmed);
    }
    {   // Malformed input.
        Core c;
        CHECK(!c.receive("", 0) && !c.receive("[]", 0) && !c.receive("{\"v\":2}", 0));
        CHECK(!c.receive(std::string(Core::max_frame + 1, ' '), 0));
        CHECK(c.receive(R"({"v":1,"type":"snapshot","sessions":[1,{},{"id":5},{"id":"x","request":[]}],"activity":{}})", 0));
        CHECK(c.sessions.size() == 1);
    }
    {   // A missed message blocks controls and asks for a full copy. Duplicates are ignored.
        Core c;
        c.connected();
        CHECK(c.outbox.size() == 1 && c.outbox[0].find("\"type\":\"hello\"") != std::string::npos);
        auto numbered = [](int seq, std::string m) { return m.replace(1, 0, "\"seq\":" + std::to_string(seq) + ","); };
        c.receive(numbered(1, snapshot()), 1000);
        CHECK(c.online);
        c.receive(numbered(1, R"({"v":1,"type":"widget_remove"})"), 1001);
        CHECK(c.online && c.changed);
        c.changed = false;
        c.receive(numbered(2, R"({"v":1,"type":"ping"})"), 1001);
        CHECK(c.online && !c.changed);  // A ping alone does not redraw the screen.
        c.outbox.clear();
        c.receive(numbered(5, R"({"v":1,"type":"ping"})"), 1002);
        CHECK(!c.online && c.changed && c.outbox.size() == 1 && c.outbox[0].find("resync") != std::string::npos);
        CHECK(!c.choose("s1", "r1", "deny", "", 1003));
        c.receive(numbered(6, snapshot()), 1004);
        CHECK(c.online && c.choose("s1", "r1", "deny", "", 1005));
    }
    {   // A display that has just started still knows how long an agent has been working.
        Core c;
        c.receive(R"({"v":1,"type":"snapshot","total":2,"sessions":[{"id":"a","state":"working","elapsed_ms":136000},{"id":"b","state":"working"}]})", 5000);
        CHECK(c.sessions.size() == 2 && c.sessions[0].started_at == -131000 && c.sessions[1].started_at == never);
        c.receive(R"({"v":1,"type":"focus","length_ms":600000,"remaining_ms":300000,"running":false,"age_ms":9000})", 5000);
        c.receive(R"({"v":1,"type":"focus","length_ms":600000,"remaining_ms":200000,"running":false,"age_ms":20000})", 5001);
        CHECK(c.focus.remaining == 300000);  // The older change loses.
    }
    {   // The Mac slept briefly and the link survived: ask for everything again, once.
        Core c;
        c.receive(snapshot(), 1000);
        CHECK(c.tick(1000 + Core::stale_ms + 1) && !c.online);
        c.outbox.clear();
        c.receive(R"({"v":1,"type":"ping"})", 6000);
        c.receive(R"({"v":1,"type":"ping"})", 6001);
        CHECK(!c.online && c.outbox.size() == 1 && c.outbox[0].find("resync") != std::string::npos);
        c.receive(snapshot(), 6002);
        CHECK(c.online);
        c.receive(R"({"v":1,"type":"show","widget":"calendar"})", 6003);
        CHECK(c.show && *c.show == "calendar");
    }
    {   // Widget actions: only what was offered, one at a time, never repeated by the device.
        Core c;
        c.receive(snapshot(), 1000);
        c.receive(R"({"v":1,"type":"widget","widget":"lamp","kind":"toggle","status":"live","actions":[{"id":"toggle","label":"On"}],"items":[{"id":"a","text":"A"}]})", 1000);
        CHECK(!c.act("lamp", "explode", "", 1000) && !c.act("none", "toggle", "", 1000) && !c.act("lamp", "toggle_item", "b", 1000));
        CHECK(c.act("lamp", "toggle", "", 1000) && !c.act("lamp", "toggle", "", 1001));
        c.receive(R"({"v":1,"type":"result","ref":1,"ok":false,"reason":"Lamp unreachable"})", 1100);
        CHECK(!c.action.waiting && c.action.message == "Lamp unreachable");
        CHECK(c.tick(5200) && c.widget("lamp")->status == "stale" && !c.act("lamp", "toggle", "", 5200));
    }
    {   // Artwork must match its stated size.
        Core c;
        c.receive(R"({"v":1,"type":"widget","widget":"m","kind":"media","status":"live"})", 0);
        c.receive(R"({"v":1,"type":"art","widget":"m","width":2,"height":2,"data":"AAAA"})", 0);
        CHECK(c.widget("m")->art.empty());
        c.receive(R"({"v":1,"type":"art","widget":"m","width":1,"height":3,"data":"AAECAwQF"})", 0);
        CHECK(c.widget("m")->art.size() == 6 && c.widget("m")->art[5] == 5);
    }
    {   // A bad layout keeps the last good one. A good one is saved and acknowledged.
        Core c;
        std::string saved;
        c.save = [&](const std::string& key, const std::string&) { saved = key; };
        c.receive(R"({"v":1,"type":"layout","revision":4,"pages":[]})", 0);
        CHECK(saved.empty() && c.layout.pages.size() == 3 && c.outbox.back().find("\"ok\":false") != std::string::npos);
        c.receive(R"({"v":1,"type":"layout","revision":5,"pages":[{"name":"A","tiles":[{"widget":"clock","span":9}]}]})", 0);
        CHECK(c.layout.revision == 0);
        c.receive(R"({"v":1,"type":"layout","revision":6,"pages":[{"name":"A","tiles":[{"widget":"clock","span":2}]}]})", 0);
        CHECK(saved == "layout" && c.layout.revision == 6 && c.outbox.back().find("\"ok\":true") != std::string::npos);
    }
    {   // Settings are clamped. Quiet hours may cross midnight.
        Core c;
        c.receive(R"({"v":1,"type":"settings","brightness":900,"idle_minutes":"x","light":true})", 0);
        CHECK(c.settings.brightness == 100 && c.settings.idle_minutes == 10 && c.settings.light);
        CHECK(Settings::within(1380, 1320, 420) && Settings::within(60, 1320, 420) && !Settings::within(720, 1320, 420) && !Settings::within(5, 7, 7));
    }
    {   // The timer runs offline, and the newest change wins after reconnecting.
        Core c;
        c.focus_action(Core::FocusAction::start, 0);
        CHECK(c.focus.left(60000) == Focus::standard - 60000);
        c.focus_action(Core::FocusAction::pause, 60000);
        c.receive(R"({"v":1,"type":"focus","length_ms":1500000,"remaining_ms":1500000,"running":true,"age_ms":50000})", 70000);
        CHECK(c.focus.started_at < 0 && c.outbox.back().find("\"focus\"") != std::string::npos);
        c.receive(R"({"v":1,"type":"focus","length_ms":600000,"remaining_ms":300000,"running":true,"age_ms":0})", 80000);
        CHECK(c.focus.left(80000) == 300000 && c.tick(380000) && c.focus.left(380000) == 0);
    }
    {   // Nothing can be decided or opened while the Mac is locked.
        Core c;
        auto locked = snapshot();
        c.receive(locked.replace(1, 0, "\"locked\":true,"), 0);
        CHECK(c.locked && !c.choose("s1", "r1", "deny", "", 1));
    }
    CHECK(!Settings::within(-1, 22 * 60, 7 * 60) && Settings::within(0, 22 * 60, 7 * 60));
    {   // Turned panels: drawing and touch agree, and every pixel lands where to_panel says.
        for (int degrees : {0, 90, 180, 270}) {
            const Rotation r{degrees, 48, 192};
            const int w = 37, h = 21, x0 = 5, y0 = 3;
            std::vector<uint16_t> from(w * h), to(w * h);
            for (int i = 0; i < w * h; ++i) from[i] = static_cast<uint16_t>(i);
            r.turn(from.data(), to.data(), w, h);
            const auto a = r.to_panel(x0, y0), b = r.to_panel(x0 + w - 1, y0 + h - 1);
            const int left = std::min(a.x, b.x), top = std::min(a.y, b.y), pitch = r.turned() ? h : w;
            for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) {
                const auto p = r.to_panel(x0 + x, y0 + y);
                CHECK(to[(p.y - top) * pitch + (p.x - left)] == from[y * w + x]);
                const auto back = r.to_ui(p.x, p.y);
                CHECK(back.x == x0 + x && back.y == y0 + y);
            }
        }
        for (int n = 0; n < 40; ++n) for (uint32_t v : {0u, 7919u, 4294967295u}) CHECK(backoff_ms(n, v) >= 1000 && backoff_ms(n, v) <= 30000);
        CHECK(backoff_ms(9, 1) >= 15000);
    }
    {   // Pairing. The companion's tests check the same code.
        CHECK(Pairing::code(std::string(32, 'a'), std::string(32, 'b'), "deskbar-test") == "395 183");
        CHECK(sha256("abc").substr(0, 4) == "\xba\x78\x16\xbf");
        Core c;
        c.device.id = "deskbar-test";
        c.device.mode = Mode::setup;
        std::string out;
        int saved = 0;
        Pairing p(c, [] { return std::string(32, 'b'); }, [&](const std::string& s) { out += s; },
                  [&](const Provision& v) { ++saved; return v.port == 47001 && v.ssid == "Home"; });
        auto say = [&](const std::string& s) { return p.receive(s.data(), s.size()); };
        const std::string provision = "@DB {\"t\":\"provision\",\"ssid\":\"Home\",\"password\":\"x\",\"host\":\"m.local\",\"port\":47001,\"key\":\"" + std::string(64, 'c') + "\"}\n";
        CHECK(!say(provision) && !say("log noise\n@DB [1]\n"));
        const std::string hello = "@DB {\"t\":\"hello\",\"nonce\":\"" + std::string(32, 'a') + "\"}\n";
        CHECK(!say(hello.substr(0, 20)) && say(hello.substr(20)));
        CHECK(c.device.mode == Mode::pairing && c.device.code == "395 183" && !say(hello));
        CHECK(!say(provision) && saved == 0);
        p.confirm(true);
        CHECK(say(provision) && saved == 1 && c.device.mode == Mode::normal && out.find("saved") != std::string::npos);
        say(hello);
        p.confirm(false);
        CHECK(!say(provision) && saved == 1 && c.device.mode == Mode::normal);
    }
    std::puts("core tests passed");
}
