#pragma once
#include <cstddef>
// Bytes LVGL holds, not counting the frame buffer. A limit of 0 means none.
extern size_t memory_limit, memory_used, memory_peak;
