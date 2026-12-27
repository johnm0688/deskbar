cmake_minimum_required(VERSION 3.24)
project(deskbar C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

# tools/bootstrap.sh places the pinned dependencies in third_party/.
set(LV_CONF_SKIP ON CACHE BOOL "" FORCE)
foreach(option CONFIG_LV_BUILD_DEMOS CONFIG_LV_BUILD_EXAMPLES CONFIG_LV_USE_THORVG CONFIG_LV_USE_THORVG_INTERNAL LV_BUILD_INSTALL)
  set(${option} OFF CACHE BOOL "" FORCE)
endforeach()
add_compile_definitions(LV_CONF_SKIP=1 LV_COLOR_FORMAT_DEFAULT=LV_COLOR_FORMAT_XRGB8888 LV_USE_STDLIB_MALLOC=255
  LV_USE_TINY_TTF=1
  LV_USE_LOG=1 LV_LOG_LEVEL=2 LV_LOG_PRINTF=1)
add_subdirectory(third_party/lvgl EXCLUDE_FROM_ALL)

add_library(deskbar_core STATIC shared/core/core.cpp shared/core/pairing.cpp)
target_include_directories(deskbar_core PUBLIC shared/core PRIVATE third_party/json)
target_compile_options(deskbar_core PRIVATE -Wall -Wextra)

add_library(deskbar_ui STATIC shared/ui/ui.cpp)
target_include_directories(deskbar_ui PUBLIC shared/ui)
target_link_libraries(deskbar_ui PUBLIC deskbar_core lvgl)
target_compile_options(deskbar_ui PRIVATE -Wall -Wextra)

find_package(SDL2 REQUIRED CONFIG)
add_executable(deskbar-sim targets/sim/main.cpp targets/sim/memory.cpp targets/sim/demo.cpp)
target_include_directories(deskbar-sim PRIVATE third_party/json)
target_link_libraries(deskbar-sim PRIVATE deskbar_ui SDL2::SDL2)
target_compile_definitions(deskbar-sim PRIVATE DESKBAR_FONTS="${CMAKE_SOURCE_DIR}/assets/fonts/embedded")
target_compile_options(deskbar-sim PRIVATE -Wall -Wextra)

enable_testing()
add_executable(core-tests tests/core_tests.cpp)
target_link_libraries(core-tests PRIVATE deskbar_core)
add_test(NAME core COMMAND core-tests)
