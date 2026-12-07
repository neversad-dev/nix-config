#!/bin/bash

export LC_ALL=C
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

if [[ "$BUTTON" != "right" ]]; then
  open 'x-apple.systempreferences:com.apple.wifi-settings-extension'
  exit 0
fi

ip=$("$CONFIG_DIR/plugins/network.sh" --address) || exit 0
[[ -n "$ip" ]] || exit 0

printf '%s' "$ip" | pbcopy

# Briefly confirm the copy, then restore the IP label.
sketchybar --set stats_ip label="Copied"
sleep 1
sketchybar --set stats_ip label="$ip"
