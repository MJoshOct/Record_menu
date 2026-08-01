# Record_menu
A shell script on Arch-based distribution using Fuzzel (menu interface) with obs-cli and other open-source tools to handle screenshot capture and screen recording from one keyboard-driven launcher

## Compatibility
Built and tested on Hyprland. Should work on other wlroots-based compositors 
(Sway, River, Wayfire) with full functionality. Window-specific screenshots 
require Hyprland or Sway specifically (uses hyprctl/swaymsg). 
Not expected to work on GNOME or KDE Plasma (Wayland) due to their lack of 
wlr-screencopy protocol support — grim/slurp/wf-recorder rely on it.

## Dependencies
- fuzzel
- slurp
- grim
- wl-clipboard (wl-copy)
- libnotify (notify-send)
- jq
- wf-recorder
- ffmpeg

## Optional
- obs-cli + OBS Studio (with WebSocket server enabled) — required only for window recording


## Usage
Run the script (bind it to a keyboard shortcut in your compositor config for quick access):

./screen_menu.sh

**Hyprland** (`hyprland.conf`):
bind = SUPER, PRINT, exec, ~/path/to/screen_menu.sh

**Sway** (`config`):
bindsym $mod+Print exec ~/path/to/screen_menu.sh

## Disclaimer
This is a personal utility script, provided as-is with no warranty. It manages background 
processes (wf-recorder, OBS) and writes files to disk — while it includes error handling, 
you should verify recordings/screenshots save correctly for your setup before relying on it 
for anything important.

## License
MIT — see [LICENSE](LICENSE) for details.
