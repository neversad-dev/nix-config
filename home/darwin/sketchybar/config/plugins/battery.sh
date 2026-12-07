#!/bin/bash

export LC_ALL=C
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

source "$CONFIG_DIR/colors.sh"

battery_info=$(pmset -g batt 2>/dev/null)

percentage=$(
  printf '%s\n' "$battery_info" |
    grep -Eo '[0-9]+%' |
    head -n 1 |
    tr -d '%'
)

# Hide the item on Macs without an internal battery.
if [[ ! "$percentage" =~ ^[0-9]+$ ]]; then
  sketchybar --set "$NAME" drawing=off \
    --set "/^${NAME}_charging_/" drawing=off \
    --set "/^${NAME}_number_/" drawing=off
  exit 0
fi

# Round to the closest 10% vertical fill glyph; the overlay shows exact charge.
fill_icons=('󰂎' '󰁺' '󰁻' '󰁼' '󰁽' '󰁾' '󰁿' '󰂀' '󰂁' '󰂂' '󰁹')
icon=${fill_icons[$(((percentage + 5) / 10))]}

if ((percentage > 75)); then
  color="$GREEN"
elif ((percentage >= 20)); then
  color="$PEACH"
else
  color="$RED"
fi

# The event payload is authoritative on plug/unplug: pmset's status can lag.
# On routine refreshes, read the power source from pmset's first line.
case "${SENDER:-}:${INFO:-}" in
  power_source_change:AC) plugged_in=1 ;;
  power_source_change:BATTERY) plugged_in=0 ;;
  *)
    plugged_in=0
    if [[ "${battery_info%%$'\n'*}" == *"'AC Power'"* ]]; then
      plugged_in=1
    fi
    ;;
esac

charging_drawing=off
number_drawing=on
bolt_y_offset=0
if ((percentage == 100)); then
  number_drawing=off
  # Move all bolt layers from the top row (+7) to the battery center.
  bolt_y_offset=-7
fi

if ((plugged_in)); then
  color="$GREEN"
  charging_drawing=on
fi

update_frequency=60
number_color=0xFFFFFFFF
outline_color=0xFF000000
if ((!plugged_in && percentage < 10)); then
  update_frequency=1
  # Blink without hiding the items, so the bar layout and click target stay put.
  if (( $(date +%s) % 2 == 0 )); then
    color=0x00000000
    number_color=0x00000000
    outline_color=0x00000000
  fi
fi

sketchybar --set "$NAME" \
  drawing=on \
  update_freq="$update_frequency" \
  icon="$icon" \
  icon.color="$color" \
  --set "/^${NAME}_charging_/" drawing="$charging_drawing" label.y_offset="$bolt_y_offset" \
  --set "/^${NAME}_number_/" drawing="$number_drawing" label="$percentage" label.color="$outline_color" \
  --set "${NAME}_number_face" label.color="$number_color"
