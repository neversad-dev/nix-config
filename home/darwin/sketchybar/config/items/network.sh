#!/bin/bash

source "$CONFIG_DIR/colors.sh"

NETWORK_WIDTH=96
NETWORK_CLICK="$CONFIG_DIR/plugins/network_click.sh"

# Overlay the zero-width IP row on the fixed-width heading. The heading centers
# its icon and text together, regardless of the length of the Wi-Fi name.
sketchybar --add item stats_ip right \
  --set stats_ip \
  icon.drawing=off \
  label="—" \
  label.color="$DARK_WHITE" \
  label.font="${SKETCHYBAR_FONT}:Semibold:11.0" \
  label.width="$NETWORK_WIDTH" \
  label.align=center \
  label.padding_left=0 \
  label.padding_right=0 \
  width=0 \
  padding_left=0 \
  padding_right=0 \
  y_offset=-5 \
  background.drawing=off \
  click_script="$NETWORK_CLICK" \
  script="$CONFIG_DIR/plugins/network.sh" \
  update_freq=30 \
  updates=when_shown \
  --subscribe stats_ip system_woke \
  --add item stats_ip_heading right \
  --set stats_ip_heading \
  icon="" \
  icon.font="${SKETCHYBAR_FONT}:Regular:9.0" \
  icon.color="$DARK_WHITE" \
  icon.padding_left=0 \
  icon.padding_right=3 \
  label="Offline" \
  label.color="$DARK_WHITE" \
  label.font="${SKETCHYBAR_FONT}:Semibold:8.0" \
  label.max_chars=15 \
  label.padding_left=0 \
  label.padding_right=0 \
  width="$NETWORK_WIDTH" \
  align=center \
  padding_left=0 \
  padding_right=0 \
  y_offset=6 \
  background.drawing=off \
  click_script="$NETWORK_CLICK"
