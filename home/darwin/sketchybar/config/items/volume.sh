#!/bin/bash

# Event-driven: volume_change fires on level changes. Muting doesn't send an
# event, so mute changes made elsewhere show up on the next volume change.
VOLUME=(
  icon="$SOUND_MID_ICON"
  icon.color="$WHITE"
  icon.width=24
  icon.align=left
  icon.padding_left=0
  icon.padding_right=0
  label.drawing=off
  padding_left=0
  # Put the gap before the date rather than between battery and volume.
  padding_right=6
  background.drawing=off
  popup.align=center
  script="$PLUGIN_DIR/volume.sh"
)

VOLUME_SLIDER=(
  icon.drawing=off
  label.drawing=off
  padding_left=10
  padding_right=10
  slider.highlight_color="$LAVENDER"
  slider.background.height=6
  slider.background.corner_radius=3
  slider.background.color="$DARK_WHITE"
  slider.knob=􀀁
  slider.knob.color="$WHITE"
  slider.knob.drawing=on
  script="$PLUGIN_DIR/volume.sh"
)

sketchybar --add item volume right \
  --set volume "${VOLUME[@]}" \
  --subscribe volume volume_change mouse.clicked system_woke \
  --add slider volume.slider popup.volume 120 \
  --set volume.slider "${VOLUME_SLIDER[@]}" \
  --subscribe volume.slider mouse.clicked
