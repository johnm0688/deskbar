#!/bin/sh
# Fetch the pinned build dependencies on macOS (with Homebrew) or Ubuntu.
# --firmware fetches only what the ESP-IDF build needs.
set -eu
cd "$(dirname "$0")/.."
mkdir -p third_party/json
if [ ! -f third_party/json/json.hpp ]; then
  curl -fsSL -o third_party/json/json.hpp https://github.com/nlohmann/json/releases/download/v3.11.3/json.hpp
fi
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1; }
[ "$(sum third_party/json/json.hpp)" = 9bea4c8066ef4a1c206b2be5a36302f8926f7fdc6087af5d20b417d0cf103ea6 ] || { echo "Unexpected json.hpp"; exit 1; }
[ "${1:-}" = --firmware ] && exit 0
if [ "$(uname)" = Darwin ]; then
  for tool in cmake ninja sdl2; do brew list "$tool" >/dev/null 2>&1 || command -v "$tool" >/dev/null || brew install "$tool"; done
else
  as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
  as_root apt-get update -qq
  as_root apt-get install -y -qq cmake ninja-build g++ git libsdl2-dev python3-pip
fi
if [ ! -d third_party/lvgl ]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch v9.6.1 https://github.com/lvgl/lvgl.git third_party/lvgl
fi
[ "$(git -C third_party/lvgl rev-parse HEAD)" = a57f5f6880774798fed780267f0c7f7ed28e4973 ] || { echo "Unexpected LVGL revision"; exit 1; }
