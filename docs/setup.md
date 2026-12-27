# Set up a display

You need a [supported board](../hardware/README.md), a USB data cable and 2.4 GHz Wi-Fi on the same network as the Mac.

1. Install the firmware. Install [ESP-IDF 5.5.7](https://docs.espressif.com/projects/esp-idf/en/v5.5.7/esp32p4/get-started/), then:

   ```bash
   . ~/esp/esp-idf/export.sh
   ```

   ```bash
   tools/firmware.py list
   ```

   ```bash
   tools/firmware.py flash waveshare-p4-8.8 /dev/cu.usbmodem101
   ```

   The first build creates `targets/esp/signing_key.pem`. **Keep a private copy.** Displays only accept
   updates signed with the key they were built with. Without it you must reinstall by USB.
2. In Deskbar, open **Settings › Displays › Add display…**, then choose the USB port and enter the Wi-Fi details.
3. Check that the same six digits show on the display and the Mac. Confirm on both.
4. Unplug from the Mac if you like. The display finds the Mac with Bonjour, or at the address you entered.

The Wi-Fi password and key are sent only after both sides confirm the code.

- **Change Wi-Fi or move to another Mac:** add the display again. Pairing replaces the old connection.
- **Lost display:** choose **Remove…**. Its key is deleted, so it can no longer connect.
- **Update:** choose **Update…** and a firmware file for that board. The display checks its signature
  and goes back to the old version if the new one does not start properly.
- **Uninstall:** use **Settings › General › Uninstall Deskbar…**. It removes Deskbar's own hooks,
  settings and keys, and leaves everything else.

## Optional parts

All are off until you turn them on in **Settings › Widgets**. macOS asks for each permission once.

| Part | Permission | What it does |
|---|---|---|
| Reminders | Reminders | Keeps your tasks the same as one list called Deskbar, which it creates. Other lists are left alone |
| Zoom calls | Accessibility | Reads and presses items in Zoom's Meeting menu. Works with English menus only |
| Add task during a call | Microphone, Speech Recognition | Listens only between **Add task** and **Stop**, or until the call ends or the Mac locks. It hears your microphone, so other callers only if they are on speakers. Nothing is sent or recorded, and only a line you add is kept. If it cannot listen, you can type the task on the Mac |
| Turn the page by itself | None | Shows a widget when you switch to an app, join a call or have a meeting soon |

Tell the others on a call before you listen. Some places require everyone's agreement.
