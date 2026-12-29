#!/bin/bash
# Data center alerts over WhatsApp (Evolution API)
#
# Reads /home/pi/Hit.txt from the Raspberry Pi of the HIT sensor over SSH (the
# same file used by the dashboard) and alerts on high temperature, flooding, gas
# and missing readings. Nothing is changed on the dashboard machine.
#
# Usage:
#   temp-alert.sh              normal run (cron, every minute)
#   temp-alert.sh --test       only shows the reading, sends nothing
#   temp-alert.sh --send-test  sends a test message to the groups

set -u

CONF="${TEMP_ALERT_CONF:-/etc/temp-alert.conf}"
STATE_DIR="${TEMP_ALERT_STATE:-/var/lib/temp-alert}"

[ -r "$CONF" ] || { echo "Configuration file $CONF not found"; exit 1; }
# shellcheck source=/dev/null
. "$CONF"

mkdir -p "$STATE_DIR"

log() {
  command -v logger >/dev/null 2>&1 && logger -t temp-alert "$*"
  [ -t 1 ] && echo "$*"
  return 0
}

read_state() { cat "$STATE_DIR/$1" 2>/dev/null || echo "$2"; }
save_state() { echo "$2" > "$STATE_DIR/$1"; }

# Gets the value of a field from the Hit.txt JSON (e.g. Temp)
field() {
  printf '%s' "$JSON" | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"?[^\",}]*" | head -n1 \
    | sed -E 's/^[^:]*:[[:space:]]*"?//; s/[[:space:]]+$//'
}

# Reads Hit.txt from the Pi. Sets TEMP, HUMIDITY, FLOOD and GAS (FLOOD/GAS: 1 = alarm, 0 = normal).
# Temp, Umid, Alag and Gas are the field names written by the sensor.
read_sensor() {
  local ssh_cmd=(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -p "$PI_PORT")
  if [ -n "$PI_PASSWORD" ]; then
    ssh_cmd=(sshpass -p "$PI_PASSWORD" "${ssh_cmd[@]}")
  else
    ssh_cmd+=(-o BatchMode=yes)
  fi
  JSON=$(timeout 30 "${ssh_cmd[@]}" "$PI_USER@$PI_HOST" "cat '$PI_FILE'" 2>/dev/null) || return 1

  TEMP=$(field Temp | tr ',' '.')
  [[ "$TEMP" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || return 1
  HUMIDITY=$(field Umid); [ -n "$HUMIDITY" ] || HUMIDITY="?"
  local f g
  f=$(field Alag); [ -n "$f" ] || f=0
  g=$(field Gas);  [ -n "$g" ] || g=1
  if [ "$f" = "0" ]; then FLOOD=0; else FLOOD=1; fi   # same logic as the dashboard: 0 = normal
  if [ "$g" = "1" ]; then GAS=0;   else GAS=1;   fi   # same logic as the dashboard: 1 = normal
  return 0
}

# Sends the text to all groups. Use \n in the text for line breaks.
# Returns an error if any group fails (the script then tries again on the next minute).
send() {
  local text="$1\n$(date '+%d/%m/%Y %H:%M')" group json code result=0
  for group in $GROUPS_LIST; do
    json=$(printf '{"number":"%s","text":"%s"}' "$group" "$text")
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 20 -X POST "$EVOLUTION_URL" \
             -H 'Content-Type: application/json' -H "apikey: $EVOLUTION_KEY" -d "$json")
    case "$code" in
      2??) log "Message sent to $group" ;;
      *)   log "ERROR sending to $group (HTTP $code)"; result=1 ;;
    esac
  done
  return $result
}

yes_no() { [ "$1" = 1 ] && echo "YES" || echo "no"; }

case "${1:-}" in
  --test)
    if read_sensor; then
      echo "Temperature: $TEMP °C | Humidity: $HUMIDITY% | Flood: $(yes_no "$FLOOD") | Gas: $(yes_no "$GAS")"
      echo "Alert from: $ALERT_TEMPERATURE °C"
      exit 0
    fi
    echo "Could not read $PI_FILE on $PI_HOST. Test the SSH connection manually."
    exit 1
    ;;
  --send-test)
    send "*🧪 Data center alert test*\n\nIf you received this, sending is working."
    exit $?
    ;;
esac

now=$(date +%s)

# ---- No sensor reading ----
if ! read_sensor; then
  failures=$(( $(read_state failures 0) + 1 ))
  save_state failures "$failures"
  log "Failed to read the sensor ($failures in a row)"
  if [ "$failures" -ge "$FAILURES_TO_ALERT" ] && [ "$(read_state no_reading 0)" != 1 ]; then
    send "*⚠️ No reading from the data center sensor*\n\nThe HIT sensor ($PI_HOST) has not responded for $failures minutes." \
      && save_state no_reading 1
  fi
  exit 0
fi
save_state failures 0

if [ "$(read_state no_reading 0)" = 1 ]; then
  send "*🟢 Sensor reading restored*\n\nTemperature: $TEMP °C" && save_state no_reading 0
fi

# ---- Temperature ----
# Alerts when ALERT_TEMPERATURE is reached and held for ALARM_DELAY seconds.
# After that, sends another message each time the highest temperature already
# reported is exceeded by RISE_STEP (e.g. 0.1). Oscillation (24.3 -> 24.1 -> 24.3)
# does not repeat the alert: a new one is sent only above 24.3.
# Calculations use tenths of a degree (integers) to avoid rounding errors.
tenths() { awk -v v="$1" 'BEGIN{ v += 0; printf "%d", (v < 0) ? v*10 - 0.5 : v*10 + 0.5 }'; }
fmt()    { awk -v d="$1" 'BEGIN{ printf "%.1f\n", d/10 }'; }

t10=$(tenths "$TEMP")
l10=$(tenths "$ALERT_TEMPERATURE")
h10=$(tenths "$HYSTERESIS")
s10=$(tenths "${RISE_STEP:-0.1}")
[ "$t10" -ge "$l10" ] && above=1 || above=0
[ "$t10" -le $(( l10 - h10 )) ] && normal=1 || normal=0
temp_high=$(read_state temp_high 0)
highest10=$(read_state highest_reported "$t10")
TEMP_FMT=$(fmt "$t10")
LIMIT_FMT=$(fmt "$l10")

if [ "$above" = 1 ]; then
  high_since=$(read_state high_since 0)
  if [ "$high_since" = 0 ]; then high_since=$now; save_state high_since "$now"; fi

  if [ "$temp_high" != 1 ]; then
    if [ $(( now - high_since )) -ge "$ALARM_DELAY" ]; then
      send "*🔴 HIGH temperature in the data center*\n\nTemperature: $TEMP_FMT °C\nHumidity: $HUMIDITY%\nLimit: $LIMIT_FMT °C" \
        && save_state temp_high 1 && save_state last_alert "$now" && save_state highest_reported "$t10"
    fi
  elif [ "$s10" -gt 0 ] && [ "$t10" -ge $(( highest10 + s10 )) ]; then
    send "*🔺 Temperature RISING in the data center*\n\nTemperature: $TEMP_FMT °C (+$(fmt $(( t10 - highest10 ))) °C)\nHumidity: $HUMIDITY%\nLimit: $LIMIT_FMT °C" \
      && save_state last_alert "$now" && save_state highest_reported "$t10"
  elif [ "$REMINDER_MIN" -gt 0 ] && [ $(( now - $(read_state last_alert 0) )) -ge $(( REMINDER_MIN * 60 )) ]; then
    send "*🔴 Temperature still HIGH*\n\nTemperature: $TEMP_FMT °C\nLimit: $LIMIT_FMT °C" \
      && save_state last_alert "$now"
  fi
else
  save_state high_since 0
  if [ "$temp_high" = 1 ] && [ "$normal" = 1 ]; then
    send "*🟢 Temperature back to normal*\n\nTemperature: $TEMP_FMT °C\nHighest temperature: $(fmt "$highest10") °C" \
      && save_state temp_high 0 && save_state highest_reported 0
  fi
fi

# ---- Flood ----
if [ "$ALERT_FLOOD" = 1 ] && [ "$FLOOD" != "$(read_state flood 0)" ]; then
  if [ "$FLOOD" = 1 ]; then
    send "*🚨 FLOOD detected in the data center*" && save_state flood 1
  else
    send "*🟢 Flood sensor back to normal*" && save_state flood 0
  fi
fi

# ---- Gas ----
if [ "$ALERT_GAS" = 1 ] && [ "$GAS" != "$(read_state gas 0)" ]; then
  if [ "$GAS" = 1 ]; then
    send "*🚨 GAS detected in the data center*" && save_state gas 1
  else
    send "*🟢 Gas sensor back to normal*" && save_state gas 0
  fi
fi

log "Temp: $TEMP °C | Humidity: $HUMIDITY% | Flood: $FLOOD | Gas: $GAS | temp_high: $(read_state temp_high 0)"
exit 0
