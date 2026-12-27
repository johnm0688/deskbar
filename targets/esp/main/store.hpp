#pragma once
#include <string>

// Small named values in flash.
namespace store {
bool start();        // false: storage was damaged and has been cleared
bool works();        // writes and reads back a value
std::string get(const char* key);
bool set(const char* key, const std::string& value);
bool erase_all();
}
