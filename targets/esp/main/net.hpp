// The network link, on its own task. The interface task exchanges whole messages with it.
#pragma once
#include <atomic>
#include <deque>
#include <mutex>
#include <string>
#include <vector>

struct Event {
    enum Kind { connected, message, disconnected } kind;
    std::string text;
};

class Net {
public:
    struct Config { std::string id, ssid, password, host, key; int port = 0; };  // key: 32 raw bytes
    void start(Config config);
    void send(std::vector<std::string> lines);
    std::vector<Event> take();
    void retry() { hurry_ = true; }
    void drop() { drop_ = true; }  // closes the connection after a protocol error
    std::string address(), note();

private:
    static void task(void* self);
    void run();
    bool session();  // true if the Mac answered
    std::string resolve();
    void post(Event event);
    void say(const std::string& note);
    void bring_up();

    Config config_;
    std::mutex mutex_;
    std::deque<Event> in_;
    std::deque<std::string> out_;
    std::string address_, note_;
    std::atomic<bool> hurry_{false}, drop_{false}, up_{false};
    friend struct NetEvents;
};
