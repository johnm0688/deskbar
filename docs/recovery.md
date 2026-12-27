# Recovery

| Problem | What to do |
|---|---|
| "Mac offline" | Check that Deskbar is running and both are on the same network. Tap **Retry**. The display also retries by itself, every 1 to 30 seconds |
| Never connects after pairing | Allow Deskbar under **System Settings › Privacy & Security › Local Network**. Then try the Mac's IP address when adding the display |
| Requests do not appear | **Settings › Agents** shows whether the hooks are complete. Choose **Repair…**, then start a new agent session |
| An agent seems to wait | Quit Deskbar. Every waiting request returns to the Mac at once |
| Agent settings look wrong | Each change saved a copy beside the file, ending in `deskbar-backup-DATE` |
| An update failed | The display keeps, or returns to, the last working version. Try again |
| Forget everything on a display | On the display: **Controls › Device › Erase** |
| The display does not start | Reinstall by USB, below |

## Reinstall by USB

This works even when the installed firmware does not start. Hold **BOOT**, press **RESET**, then release **BOOT**. Then run:

```bash
tools/firmware.py flash BOARD PORT
```

To also erase the pairing, run this first:

```bash
esptool.py --port PORT erase_flash
```

Firmware uses signed updates but not irreversible secure boot or flash encryption, so USB recovery always
stays possible. It also means someone holding the display could read its Wi-Fi password and key from
flash. If one is lost, remove it in Deskbar and change the Wi-Fi password.
