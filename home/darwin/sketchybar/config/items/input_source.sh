#!/bin/bash

INPUT_SOURCE=(
  update_freq=1
  width=22
  align=center
  icon.font="$FONT:Regular:16.0"
  icon.padding_left=0
  icon.padding_right=0
  label.drawing=off
  background.padding_right=0
  background.padding_left=5
  script="$PLUGIN_DIR/get_input_source.sh"
  # Use macOS's Select the previous input source shortcut (Control+Space).
  click_script="/usr/bin/osascript -e 'tell application \"System Events\" to key code 49 using {control down}'"
)

sketchybar --add item input_source right \
  --set input_source "${INPUT_SOURCE[@]}"
