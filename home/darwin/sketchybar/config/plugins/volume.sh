#!/bin/bash

export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:/etc/profiles/per-user/$(id -un)/bin:$PATH"

source "$CONFIG_DIR/icons.sh"
source "$CONFIG_DIR/colors.sh"

populate_outputs() {
  local current outputs id label
  sketchybar --remove '/^volume\.output\./'
  current=$(SwitchAudioSource -c -t output -f json | jq -r '.id') || return
  outputs=$(SwitchAudioSource -a -t output -f json | jq -r '[.id, .name] | @tsv') || return
  while IFS=$'\t' read -r id label; do
    [[ "$id" =~ ^[0-9]+$ ]] || continue
    [[ "$id" == "$current" ]] && label="✓ $label"
    sketchybar --add item "volume.output.$id" popup.volume \
      --set "volume.output.$id" icon.drawing=off label="$label" \
      background.drawing=off script="$CONFIG_DIR/plugins/volume.sh" \
      --subscribe "volume.output.$id" mouse.clicked
  done <<< "$outputs"
}

case "${NAME}:${SENDER:-}" in
volume.output.*:mouse.clicked)
  [[ "${BUTTON:-left}" == left ]] || exit 0
  id=${NAME##*.}
  [[ "$id" =~ ^[0-9]+$ ]] || exit 1
  SwitchAudioSource -t output -i "$id" || exit 1
  sketchybar --set volume popup.drawing=off
  ;;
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
    if [[ "$(sketchybar --query volume | jq -r '.popup.drawing')" == on ]]; then
      sketchybar --set volume popup.drawing=off
      exit 0
    fi
    populate_outputs
    open_popup=1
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

if [[ ! "$volume" =~ ^[0-9]+$ ]]; then
  sketchybar --set volume icon="$SOUND_MID_ICON" icon.color="$DARK_WHITE" \
    --set volume.slider drawing=off
else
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
    --set volume.slider drawing=on slider.percentage="$volume"
fi
if [[ "${open_popup:-}" == 1 ]]; then
  sketchybar --set volume popup.drawing=on
fi
