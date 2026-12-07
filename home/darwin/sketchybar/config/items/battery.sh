#!/bin/bash

source "$CONFIG_DIR/colors.sh"

BATTERY_ICON_WIDTH=36
BATTERY_DATE_GAP=10
BATTERY_WIDTH=$((BATTERY_ICON_WIDTH + BATTERY_DATE_GAP))
BATTERY_SETTINGS="open 'x-apple.systempreferences:com.apple.Battery-Settings.extension'"

sketchybar --add item stats_battery right \
  --set stats_battery \
  icon="󰂎" \
  icon.font="${SKETCHYBAR_FONT}:Regular:26.0" \
  icon.color="$GREEN" \
  icon.width="$BATTERY_ICON_WIDTH" \
  icon.align=center \
  icon.padding_left=0 \
  icon.padding_right=0 \
  label.drawing=off \
  width="$BATTERY_WIDTH" \
  align=left \
  padding_left=0 \
  padding_right=0 \
  background.drawing=off \
  click_script="$BATTERY_SETTINGS" \
  script="$CONFIG_DIR/plugins/battery.sh" \
  update_freq=60 \
  updates=when_shown \
  --subscribe stats_battery system_woke power_source_change

# SketchyBar has no text stroke setting. Draw four black copies around
# each white glyph, then draw its face over their centers.
add_battery_overlay_layer() {
  local item="stats_battery_$1" text="$2" font="$3" dx="$4" dy="$5" color="$6"
  sketchybar --add item "$item" right \
    --set "$item" \
    drawing=off \
    icon.drawing=off \
    label="$text" \
    label.font="${SKETCHYBAR_FONT}:$font" \
    label.color="$color" \
    label.width="$BATTERY_ICON_WIDTH" \
    label.align=center \
    label.padding_left="$dx" \
    label.padding_right="$((-dx))" \
    width=0 \
    padding_left=0 \
    padding_right="-$BATTERY_ICON_WIDTH" \
    y_offset="$dy" \
    background.drawing=off \
    click_script="$BATTERY_SETTINGS"
}

add_battery_outline() {
  local group="$1" text="$2" font="$3" x="$4" y="$5"
  add_battery_overlay_layer "${group}_left" "$text" "$font" "$((x - 1))" "$y" 0xFF000000
  add_battery_overlay_layer "${group}_right" "$text" "$font" "$((x + 1))" "$y" 0xFF000000
  add_battery_overlay_layer "${group}_top" "$text" "$font" "$x" "$((y + 1))" 0xFF000000
  add_battery_overlay_layer "${group}_bottom" "$text" "$font" "$x" "$((y - 1))" 0xFF000000
  add_battery_overlay_layer "${group}_face" "$text" "$font" "$x" "$y" 0xFFFFFFFF
}

# Stack the charging bolt above the number on the same horizontal center.
add_battery_outline charging '' 'Regular:9.0' 1 7
add_battery_outline number '--' 'Semibold:11.0' 1 -5
