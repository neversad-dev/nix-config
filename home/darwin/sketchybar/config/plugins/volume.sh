#!/bin/bash

export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

source "$CONFIG_DIR/icons.sh"
source "$CONFIG_DIR/colors.sh"

case "${NAME}:${SENDER:-}" in
volume.slider:mouse.clicked)
  # SketchyBar sends this event on a track click or when a drag is released.
  if [[ "${PERCENTAGE:-}" =~ ^[0-9]+$ ]] && osascript -e "set volume output volume $PERCENTAGE"; then
    sketchybar --set volume popup.drawing=off
  fi
  exit 0
  ;;
volume:mouse.clicked)
  case "${BUTTON:-left}" in
  right)
    # Muting doesn't fire volume_change, so refresh from the new settings below.
    osascript -e 'set volume output muted (not (output muted of (get volume settings)))' || exit 1
    ;;
  left)
    sketchybar --set volume popup.drawing=toggle
    exit 0
    ;;
  *) exit 0 ;;
  esac
  ;;
esac

read -r volume muted <<< "$(
  osascript -e 'set s to get volume settings' \
    -e 'return (output volume of s as text) & " " & (output muted of s as text)'
)"
# Prefer the event payload: it's the level that triggered this update.
if [[ "${SENDER:-}" == "volume_change" && "${INFO:-}" =~ ^[0-9]+$ ]]; then
  volume="$INFO"
fi

color="$WHITE"
if [[ "$muted" == "true" || "$volume" == "0" ]]; then
  icon="$SOUND_MUT_ICON"
  color="$DARK_WHITE"
elif ((volume >= 75)); then
  icon="$SOUND_FUL_ICON"
elif ((volume >= 50)); then
  icon="$SOUND_HIG_ICON"
elif ((volume >= 25)); then
  icon="$SOUND_MID_ICON"
else
  icon="$SOUND_LOW_ICON"
fi

sketchybar --set volume icon="$icon" icon.color="$color" \
  --set volume.slider slider.percentage="$volume"
