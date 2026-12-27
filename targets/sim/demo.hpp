#pragma once
#include <cstdint>
#include <string>
#include <vector>

#include "ui.hpp"

// A stand-in companion with invented data. It never opens a socket.
class Demo {
public:
    static constexpr int planned = 20, count = 33;  // The plan's 20 screens, then production states.
    static const char* name(int screen);
    std::vector<std::string> show(int screen, deskbar::Core& core, deskbar::Ui& ui, int64_t now);
    std::vector<std::string> handle(const std::string& line, int64_t now);
    std::vector<std::string> tick(int64_t now);

private:
    std::vector<std::string> widgets() const;
    bool offline_ = false, lamp_ = true, playing_ = true, muted_ = false, done_[3] = {false, false, true};
    int target_ = 21;
    int64_t next_ = -1, ping_ = 0;
};
