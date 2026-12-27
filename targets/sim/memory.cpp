// LVGL's memory, counted, so a display with less of it can be tried on a computer.
#include "memory.hpp"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "lvgl.h"

size_t memory_limit = 0, memory_used = 0, memory_peak = 0;
static constexpr size_t header = 16;  // Keeps the usual alignment.

static void count(size_t added, size_t removed) {
    memory_used += added - removed;
    memory_peak = std::max(memory_peak, memory_used);
    if (memory_limit && memory_used > memory_limit) {
        std::fprintf(stderr, "Out of memory: the interface needed more than %zu KB.\n", memory_limit / 1024);
        std::_Exit(3);
    }
}

extern "C" {
void lv_mem_init(void) {}
void lv_mem_deinit(void) {}
lv_mem_pool_t lv_mem_add_pool(void*, size_t) { return nullptr; }
void lv_mem_remove_pool(lv_mem_pool_t) {}
void* lv_realloc_core(void* p, size_t size) {
    auto* old = p ? static_cast<char*>(p) - header : nullptr;
    size_t before = 0;
    if (old) std::memcpy(&before, old, sizeof before);
    auto* made = static_cast<char*>(std::realloc(old, size + header));
    if (!made) return nullptr;
    std::memcpy(made, &size, sizeof size);
    count(size, before);
    return made + header;
}
void* lv_malloc_core(size_t size) { return lv_realloc_core(nullptr, size); }
void lv_free_core(void* p) {
    if (!p) return;
    size_t size = 0;
    std::memcpy(&size, static_cast<char*>(p) - header, sizeof size);
    count(0, size);
    std::free(static_cast<char*>(p) - header);
}
void lv_mem_monitor_core(lv_mem_monitor_t*) {}
lv_result_t lv_mem_test_core(void) { return LV_RESULT_OK; }
}
