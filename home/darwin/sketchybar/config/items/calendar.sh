#!/bin/bash

CALENDAR=(
  # Reserve 6px on the time side without changing the battery-to-date gap.
  width=88
  label.width=88
  label.align=center
  label.padding_left=0
  label.padding_right=6
  background.padding_left=0
  background.padding_right=0
  update_freq=60
  icon=􀧞
  icon.drawing=off
  icon.color="$SKY"
  label.font="$FONT:Semibold:13.0"
  script="$PLUGIN_DIR/calendar.sh"
  click_script="open \"itsycal://date/now\""
)

sketchybar --add item calendar right \
  --set calendar "${CALENDAR[@]}" \
  --subscribe calendar system_woke
