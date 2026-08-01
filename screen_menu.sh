#!/bin/bash
set -uo pipefail

SHOT_DIR="$HOME/Pictures/Screenshots"
REC_DIR="$HOME/Videos/captures"
mkdir -p "$SHOT_DIR" "$REC_DIR"

PID_FILE="/tmp/wf-recorder-${USER:-$(id -un)}.pid"
META_FILE="/tmp/wf-recorder-${USER:-$(id -un)}.meta"

TIMESTAMP=$(date +%Y-%m-%d_%H-%M-%S)
SHOT_FILE="$SHOT_DIR/$TIMESTAMP.png"

# ---- dependency check -------------------------------------------------
REQUIRED_CMDS=(fuzzel slurp grim wl-copy notify-send jq wf-recorder ffmpeg)
MISSING=()
for cmd in "${REQUIRED_CMDS[@]}"; do
  command -v "$cmd" >/dev/null 2>&1 || MISSING+=("$cmd")
done
if [ "${#MISSING[@]}" -gt 0 ]; then
  notify-send -u critical "Missing dependencies" "${MISSING[*]}" 2>/dev/null
  echo "Missing required tools: ${MISSING[*]}" >&2
  exit 1
fi

# obs-cli is only needed for the OBS-backed recording option, so it's
# checked lazily rather than blocking the whole menu if it's absent.
have_obs_cli() { command -v obs-cli >/dev/null 2>&1; }

# ---- helper: get focused window geometry (Hyprland or Sway) -----------
get_window_geometry() {
  if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && command -v hyprctl >/dev/null 2>&1; then
    hyprctl activewindow -j | jq -r '
      if .at and .size then "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])" else empty end'
  elif [ -n "${SWAYSOCK:-}" ] && command -v swaymsg >/dev/null 2>&1; then
    swaymsg -t get_tree | jq -r '
      .. | select(.type? == "con" and .focused? == true) |
      "\(.rect.x),\(.rect.y) \(.rect.width)x\(.rect.height)"' | head -n1
  fi
}

# ---- helper: is a recording currently running? -------------------------
recording_pid_alive() {
  [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE" 2>/dev/null)" 2>/dev/null
}

CHOICE=$(printf \
  "  Screenshot — region\n  Screenshot — window\n  Screenshot — fullscreen\n  Screenshot — region (5s delay)\n  Record — region\n  Record — window\n  Record — fullscreen\n  Record — stop" |
  fuzzel --dmenu --prompt=" Action: " --lines=8)

[ -z "$CHOICE" ] && exit 0

take_screenshot() {
  local region="$1"
  if [ -n "$region" ]; then
    grim -g "$region" "$SHOT_FILE" || {
      notify-send -u critical "Screenshot failed" "grim could not capture that region"
      exit 1
    }
  else
    grim "$SHOT_FILE" || {
      notify-send -u critical "Screenshot failed"
      exit 1
    }
  fi
  wl-copy <"$SHOT_FILE"
  notify-send "Screenshot saved" "$SHOT_FILE"
}

case "$CHOICE" in
*"Screenshot — region")
  REGION=$(slurp) || {
    notify-send "Screenshot cancelled"
    exit 0
  }
  sleep 0.2
  take_screenshot "$REGION"
  ;;

*"Screenshot — window")
  sleep 0.2
  REGION=$(get_window_geometry)
  if [ -z "$REGION" ]; then
    notify-send -u critical "Screenshot failed" "No focused window detected"
    exit 1
  fi
  take_screenshot "$REGION"
  ;;

*"Screenshot — fullscreen")
  sleep 0.2
  take_screenshot ""
  ;;

*"Screenshot — region (5s delay)")
  sleep 5
  REGION=$(slurp) || {
    notify-send "Screenshot cancelled"
    exit 0
  }
  take_screenshot "$REGION"
  ;;

*"Record — region" | *"Record — fullscreen") #using FFMPEG for recording region
  if recording_pid_alive; then
    notify-send -u critical "Recording already in progress" "Stop it first"
    exit 1
  fi

  QUALITY=$(printf \
    "  High — slow encode, small file\n  Medium — balanced\n  Low — fast encode, larger file\n  Lossless — no compression" |
    fuzzel --dmenu --prompt=" Quality: " --lines=4)
  [ -z "$QUALITY" ] && {
    notify-send "Recording cancelled"
    exit 0
  }

  case "$QUALITY" in
  *"High"*) FFMPEG_ARGS=(-c:v libx265 -crf 22 -preset slow) ;;
  *"Medium"*) FFMPEG_ARGS=(-c:v libx265 -crf 28 -preset medium) ;;
  *"Low"*) FFMPEG_ARGS=(-c:v libx265 -crf 34 -preset fast) ;;
  *"Lossless"*) FFMPEG_ARGS=() ;;
  *)
    notify-send "Recording cancelled"
    exit 0
    ;;
  esac

  FORMAT=$(printf "  mp4\n  mkv\n  webm" | fuzzel --dmenu --prompt=" Format: " --lines=3)
  case "$FORMAT" in
  *"mp4") EXT="mp4" ;;
  *"mkv") EXT="mkv" ;;
  *"webm") EXT="webm" ;;
  *)
    notify-send "Recording cancelled"
    exit 0
    ;;
  esac

  FPS=$(printf "  30fps\n  45fps\n  60fps" | fuzzel --dmenu --prompt=" FPS: " --lines=3)
  case "$FPS" in
  *"30"*) FPS_VAL=30 ;;
  *"45"*) FPS_VAL=45 ;;
  *"60"*) FPS_VAL=60 ;;
  *)
    notify-send "Recording cancelled"
    exit 0
    ;;
  esac

  REC_RAW="$REC_DIR/${TIMESTAMP}_raw.mp4"
  REC_FILE="$REC_DIR/$TIMESTAMP.$EXT"

  sleep 0.2

  case "$CHOICE" in
  *"Record — region")
    REGION=$(slurp) || {
      notify-send "Recording cancelled"
      exit 0
    }
    wf-recorder -g "$REGION" -r "$FPS_VAL" -f "$REC_RAW" &
    ;;
  *"Record — fullscreen") #recording using wf-recorder as backend
    wf-recorder -r "$FPS_VAL" -f "$REC_RAW" &
    ;;
  esac

  REC_PID=$!
  # confirm the process actually started (e.g. didn't die instantly on bad geometry)
  sleep 0.3
  if ! kill -0 "$REC_PID" 2>/dev/null; then
    notify-send -u critical "Recording failed to start"
    exit 1
  fi

  echo "$REC_PID" >"$PID_FILE"
  printf '%s|%s|%s\n' "$REC_RAW" "$REC_FILE" "${FFMPEG_ARGS[*]}" >"$META_FILE"
  notify-send "Recording started" "Stop with the menu → Record — stop"
  ;;

*"Record — stop")
  if ! recording_pid_alive; then
    # no wf-recorder session — check if OBS is the one recording instead
    if have_obs_cli && pgrep -x obs >/dev/null 2>&1; then
      STATUS=$(obs-cli recording status 2>/dev/null)
      if grep -qi "active\|true\|recording" <<<"$STATUS"; then
        obs-cli recording stop >/dev/null 2>&1
        notify-send "OBS recording stopped" "Check OBS for the saved file location"
        exit 0
      fi
    fi
    notify-send -u critical "No active recording"
    rm -f "$PID_FILE" "$META_FILE"
    exit 1
  fi

  REC_PID=$(cat "$PID_FILE")
  kill -INT "$REC_PID" 2>/dev/null # SIGINT lets wf-recorder finalize the file cleanly

  # wait for it to actually exit (up to ~10s) so the raw file is flushed/valid
  for _ in $(seq 1 50); do
    kill -0 "$REC_PID" 2>/dev/null || break
    sleep 0.2
  done
  kill -0 "$REC_PID" 2>/dev/null && kill -9 "$REC_PID" 2>/dev/null

  rm -f "$PID_FILE"

  META=$(cat "$META_FILE" 2>/dev/null)
  rm -f "$META_FILE"

  RAW=$(cut -d'|' -f1 <<<"$META")
  OUT=$(cut -d'|' -f2 <<<"$META")
  FFARGS_STR=$(cut -d'|' -f3 <<<"$META")
  read -ra FFARGS <<<"$FFARGS_STR"

  if [ ! -s "$RAW" ]; then
    notify-send -u critical "Recording failed" "No data captured"
    exit 1
  fi

  if [ "${#FFARGS[@]}" -eq 0 ]; then
    mv "$RAW" "$OUT"
    notify-send "Recording saved" "$OUT"
  else
    notify-send "Compressing…" "This may take a moment"
    if ffmpeg -y -i "$RAW" "${FFARGS[@]}" -c:a copy "$OUT" </dev/null >/tmp/ffmpeg-screen_menu.log 2>&1; then
      rm -f "$RAW"
      notify-send "Recording saved" "$OUT"
    else
      notify-send -u critical "Compression failed" "Raw file kept at $RAW"
    fi
  fi
  ;;

*"Record — window") #uses obs in window recording
  if ! have_obs_cli; then
    notify-send -u critical "obs-cli not found" "Install it: yay -S obs-cli"
    exit 1
  fi

  if ! pgrep -x obs >/dev/null 2>&1; then
    notify-send "Launching OBS…" "Pick your window source in OBS, then run Record — window again to start"
    setsid -f obs >/tmp/obs-screen_menu.log 2>&1 &

    # wait for the websocket to come up (up to ~15s) before trying to talk to it
    READY=0
    for _ in $(seq 1 30); do
      if obs-cli recording status >/dev/null 2>&1; then
        READY=1
        break
      fi
      sleep 0.5
    done
    if [ "$READY" -eq 0 ]; then
      notify-send -u critical "OBS didn't respond" "Check that WebSocket server is enabled (Tools → WebSocket Server Settings)"
      exit 1
    fi
    # OBS just started — let the user pick scene/source before recording starts
    exit 0
  fi

  if obs-cli recording toggle >/dev/null 2>&1; then
    STATUS=$(obs-cli recording status 2>/dev/null)
    if grep -qi "active\|true\|recording" <<<"$STATUS"; then
      notify-send "OBS recording started" "Window capture is tracked by OBS, safe to switch workspaces"
    else
      notify-send "OBS recording stopped" "Check OBS for the saved file location"
    fi
  else
    notify-send -u critical "Could not reach OBS" "Is the WebSocket server enabled and obs-cli configured with the right port/password?"
    exit 1
  fi
  ;;

*)
  exit 0
  ;;
esac
