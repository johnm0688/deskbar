#!/bin/sh
# Build the display and companion, then assemble build/Deskbar.app.
set -eu
cd "$(dirname "$0")/.."
cmake -S . -B build -G Ninja -DCMAKE_PREFIX_PATH="$(brew --prefix)" >/dev/null
cmake --build build --target deskbar-sim core-tests
swift build -c release --package-path apps/mac
BIN=$(swift build -c release --package-path apps/mac --show-bin-path)
APP=build/Deskbar.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/fonts"
# Replace files atomically so a running hook or app is never half written.
put() { cp "$1" "$2.new"; mv -f "$2.new" "$2"; }
put "$BIN/Deskbar" "$APP/Contents/MacOS/Deskbar"
put "$BIN/deskbar-hook" "$APP/Contents/Helpers/deskbar-hook"
put build/deskbar-sim "$APP/Contents/Helpers/deskbar-sim"
rm -f "$APP/Contents/Resources/fonts/"*
cp assets/fonts/embedded/*.ttf assets/fonts/*LICENSE* "$APP/Contents/Resources/fonts/"
# Carry SDL inside the app so it runs without Homebrew. Current Homebrew SDL2 is a layer that loads SDL3.
LIBS="$APP/Contents/Frameworks"
mkdir -p "$LIBS"
linked=$(otool -L "$APP/Contents/Helpers/deskbar-sim" | awk '/libSDL2/ {print $1}')
if [ "${linked#@}" = "$linked" ]; then
  put "$linked" "$LIBS/libSDL2-2.0.0.dylib"
  sdl3="$(brew --prefix)/opt/sdl3/lib/libSDL3.0.dylib"
  if strings - "$linked" | grep -q libSDL3; then put "$sdl3" "$LIBS/libSDL3.dylib"; fi
  chmod u+w "$LIBS"/*.dylib
  for lib in "$LIBS"/*.dylib; do install_name_tool -id "@rpath/$(basename "$lib")" "$lib" 2>/dev/null; codesign --force -s - "$lib"; done
  install_name_tool -change "$linked" "@loader_path/../Frameworks/libSDL2-2.0.0.dylib" "$APP/Contents/Helpers/deskbar-sim" 2>/dev/null
fi
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.deskbar</string>
<key>CFBundleName</key><string>Deskbar</string>
<key>CFBundleExecutable</key><string>Deskbar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$(cat VERSION)</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSCalendarsFullAccessUsageDescription</key><string>Shows your next events on the display. Deskbar never changes your calendar.</string>
<key>NSRemindersFullAccessUsageDescription</key><string>Keeps your tasks in step with a Reminders list called Deskbar.</string>
<key>NSMicrophoneUsageDescription</key><string>Hears a task during a call, only after you tap Add task.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Turns what is said into text on this Mac, only after you tap Add task.</string>
<key>NSAppleEventsUsageDescription</key><string>Shows and controls what is playing in Music or Spotify.</string>
<key>NSLocalNetworkUsageDescription</key><string>Connects to your paired display.</string>
<key>NSBonjourServices</key><array><string>_deskbar._tcp</string></array>
</dict></plist>
P
for f in Helpers/deskbar-hook Helpers/deskbar-sim; do codesign --force -s - "$APP/Contents/$f"; done
codesign --force -s - "$APP"
echo "Built $APP"
