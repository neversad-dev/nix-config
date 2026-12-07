#!/bin/bash

export LC_ALL=C
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

interface=$(
  route -n get default 2>/dev/null |
    awk '/interface:/ {print $2; exit}'
)
if [[ -z "$interface" ]]; then
  interface=$(route -n get -inet6 default 2>/dev/null | awk '/interface:/ {print $2; exit}')
fi

ip=""
if [[ -n "$interface" ]]; then
  ip=$(ipconfig getifaddr "$interface" 2>/dev/null)
  if [[ -z "$ip" ]]; then
    # Tunnel interfaces can have an address that ipconfig does not report.
    ip=$(ifconfig "$interface" 2>/dev/null | awk '$1 == "inet" {print $2; exit}')
  fi
fi

if [[ "$1" == --address ]]; then
  [[ -n "$ip" ]] && printf '%s\n' "$ip"
  exit
fi

source "$CONFIG_DIR/colors.sh"

heading_color="$WHITE"
case "$interface" in
  '')
    heading="Offline"
    glyph=""
    heading_color="$DARK_WHITE"
    ;;
  utun*|tun*|tap*|ppp*|ipsec*)
    heading="VPN"
    glyph=""
    ;;
  *)
    port=$(networksetup -listallhardwareports 2>/dev/null | awk -v dev="$interface" '
      /^Hardware Port: / { port = substr($0, length("Hardware Port: ") + 1) }
      $1 == "Device:" && $2 == dev { print port; exit }
    ')
    case "$port" in
      Wi-Fi|AirPort)
        # macOS can redact the SSID even when the Wi-Fi interface is connected.
        ssid=$(ipconfig getsummary "$interface" 2>/dev/null | awk '
          /^[[:space:]]*SSID[[:space:]]*:/ {
            sub(/^[[:space:]]*SSID[[:space:]]*:[[:space:]]*/, "")
            if ($0 != "<redacted>") print
            exit
          }')
        heading="${ssid:-Wi-Fi}"
        glyph=""
        # Only use RSSI for the connected network, not nearby scan results.
        rssi=$(system_profiler SPAirPortDataType 2>/dev/null | awk '
          /Other Local Wi-Fi Networks:/ { current = 0 }
          /Current Network Information:/ { current = 1 }
          current && /Signal \/ Noise:/ { print $(NF - 4); exit }
        ')
        if [[ "$rssi" =~ ^-[0-9]+$ ]]; then
          if ((rssi >= -65)); then
            wifi_color="$GREEN"
          elif ((rssi >= -75)); then
            wifi_color="$YELLOW"
          else
            wifi_color="$RED"
          fi
        fi
        ;;
      *Ethernet*|*LAN*|Thunderbolt*)
        heading="Wired"
        glyph="󰈀"
        ;;
      *)
        heading="Network"
        glyph=""
        ;;
    esac
    ;;
esac

label="$ip"
color="$WHITE"
if [[ -z "$ip" ]]; then
  color="$DARK_WHITE"
  if [[ -n "$interface" ]]; then
    label="No IPv4"
  else
    label="—"
  fi
fi

sketchybar --set "$NAME" \
  label="$label" \
  label.color="$color" \
  --set "${NAME}_heading" \
  icon="$glyph" \
  icon.color="${wifi_color:-$heading_color}" \
  label="$heading" \
  label.color="$heading_color"
