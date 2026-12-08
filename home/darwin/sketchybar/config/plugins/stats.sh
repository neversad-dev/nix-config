#!/bin/bash

export LC_ALL=C
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

source "$CONFIG_DIR/colors.sh"

metric_color() {
  local value="$1"
  local normal="$2"
  local warning_at="$3"
  local critical_at="$4"

  if ((value >= critical_at)); then
    printf '%s' "$RED"
  elif ((value >= warning_at)); then
    printf '%s' "$YELLOW"
  else
    printf '%s' "$normal"
  fi
}

case "$NAME" in
stats_cpu)
  # Use the second sample; the first can contain stale cumulative values.
  usage=$(
    top -l 2 -n 0 2> /dev/null | awk '
        /CPU usage:/ {
          for (i = 1; i <= NF; i++) {
            if ($i == "idle") {
              idle = $(i - 1)
              gsub(/%/, "", idle)
            }
          }
        }

        END {
          if (idle != "") {
            printf "%.0f", 100 - idle
          }
        }
      '
  )

  [[ "$usage" =~ ^[0-9]+$ ]] || exit 0

  color=$(metric_color "$usage" "$SKY" 70 90)
  ;;

stats_ram)
  total_bytes=$(sysctl -n hw.memsize 2> /dev/null)
  usage=$(
    vm_stat 2> /dev/null | awk -v total="$total_bytes" '
        NR == 1 { page_size = $(NF - 1) + 0 }
        /^Pages active:/ { active = $NF + 0; have_active = 1 }
        /^Pages wired down:/ { wired = $NF + 0; have_wired = 1 }
        /^Pages occupied by compressor:/ { compressed = $NF + 0; have_compressed = 1 }
        END {
          # Count resident active, wired, and compressed pages, not inactive cache.
          if (total > 0 && page_size > 0 && have_active && have_wired && have_compressed) {
            printf "%.0f", 100 * (active + wired + compressed) * page_size / total
          }
        }
      '
  )

  [[ "$usage" =~ ^[0-9]+$ ]] || exit 0

  color=$(metric_color "$usage" "$PEACH" 85 95)
  ;;

stats_ssd)
  # Measure the APFS Data volume, not the read-only system snapshot.
  usage=$(
    df -kP /System/Volumes/Data 2> /dev/null |
      awk 'NR == 2 {
          gsub(/%/, "", $5)
          print $5
        }'
  )

  [[ "$usage" =~ ^[0-9]+$ ]] || exit 0

  color=$(metric_color "$usage" "$PEACH" 80 90)
  ;;
*)
  exit 0
  ;;
esac

sketchybar --set "$NAME" \
  label="${usage}%" \
  label.color="$color"
