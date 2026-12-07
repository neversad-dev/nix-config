#!/bin/bash

TIME=(
  width=51
  align=center
  label.padding_left=0
  label.padding_right=0
  background.padding_left=0
  background.padding_right=0
  update_freq=10
  icon.drawing=off
  label.font="$FONT:Semibold:13.0"
  script="$PLUGIN_DIR/time.sh"
  click_script="$PLUGIN_DIR/zen.sh"

)

sketchybar --add item time right \
  --set time "${TIME[@]}"
