#!/bin/bash

source "$CONFIG_DIR/colors.sh"

STATS_PLUGIN="$CONFIG_DIR/plugins/stats.sh"

add_system_metric() {
  local item="$1"
  local title="$2"
  local frequency="$3"
  local click_script="$4"
  local heading="${item}_heading"

  local column_width=32

  # Add the zero-width heading first so both rows share the same right anchor.
  sketchybar --add item "$heading" right \
    --set "$heading" \
    icon.drawing=off \
    label="$title" \
    label.font="${SKETCHYBAR_FONT}:Semibold:8.0" \
    label.color="$WHITE" \
    label.width="$column_width" \
    label.align=center \
    label.padding_left=0 \
    label.padding_right=0 \
    width=0 \
    padding_left=0 \
    padding_right=0 \
    y_offset=6 \
    background.drawing=off \
    click_script="$click_script"

  # Bottom row: dynamically updated percentage
  sketchybar --add item "$item" right \
    --set "$item" \
    icon.drawing=off \
    label="--%" \
    label.font="${SKETCHYBAR_FONT}:Semibold:11.0" \
    label.width="$column_width" \
    label.align=center \
    label.padding_left=0 \
    label.padding_right=0 \
    width="$column_width" \
    padding_left=0 \
    padding_right=0 \
    y_offset=-5 \
    background.drawing=off \
    script="$STATS_PLUGIN" \
    update_freq="$frequency" \
    updates=when_shown \
    click_script="$click_script"
}

ACTIVITY_MONITOR="open -a 'Activity Monitor'"
STORAGE_SETTINGS="open 'x-apple.systempreferences:com.apple.settings.Storage'"

# Right-side items are added right to left.
add_system_metric stats_ssd SSD 60 "$STORAGE_SETTINGS"
add_system_metric stats_ram RAM 5 "$ACTIVITY_MONITOR"
add_system_metric stats_cpu CPU 5 "$ACTIVITY_MONITOR"
