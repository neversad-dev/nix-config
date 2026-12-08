#!/bin/bash

set_zen_items_drawing() {
  sketchybar --set '/^apple\.logo/' drawing="$1" \
    --set '/^stats_/' drawing="$1" \
    --set calendar drawing="$1" \
    --set space_separator drawing="$1" \
    --set front_app drawing="$1" \
    --set volume drawing="$1" \
    --set volume popup.drawing=off \
    --set input_source drawing="$1" \
    --set status_group drawing="$1" \
    --set '/^status_group_gap/' drawing="$1" \
    --set controls_group drawing="$1"
}

zen_on() {
  set_zen_items_drawing off
}

zen_off() {
  # Refresh the restored widgets immediately, including battery availability.
  set_zen_items_drawing on && sketchybar --update
}

if [ "$1" = "on" ]; then
  zen_on
elif [ "$1" = "off" ]; then
  zen_off
else
  if [ "$(sketchybar --query apple.logo1 | jq -r '.geometry.drawing')" = "on" ]; then
    zen_on
  else
    zen_off
  fi
fi
