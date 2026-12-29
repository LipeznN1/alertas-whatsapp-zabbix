#!/bin/bash
# Checks whether the alerts are working:
#   - Evolution (containers and API)
#   - WhatsApp connected and in the groups
#   - data center temperature (cron running and sensor reading)
#   - Zabbix sending the messages (optional, asks for the URL and an API token)
#
# Runs on the Evolution server. Does not change anything or send messages.
#
# Usage:
#   sudo bash check-alerts.sh                         asks for the Zabbix URL (Enter skips)
#   sudo bash check-alerts.sh http://IP/zabbix        uses this URL, only asks for the token

set -u
shopt -s lastpipe   # keeps the failure count working inside "| show"

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo: sudo bash $0 $*"
  exit 1
fi

CONF="${TEMP_ALERT_CONF:-/etc/temp-alert.conf}"
EVO_ENV="${EVO_ENV:-/opt/evolution/.env}"
CRON=/etc/cron.d/temp-alert
problems=0
warnings=0

if [ -t 1 ]; then
  GREEN=$'\e[32m'; RED=$'\e[31m'; YELLOW=$'\e[33m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
else
  GREEN=""; RED=""; YELLOW=""; BOLD=""; RESET=""
fi
ok()    { echo "  ${GREEN}OK${RESET}     $*"; }
fail()  { echo "  ${RED}FAIL${RESET}   $*"; problems=$((problems + 1)); }
warn()  { echo "  ${YELLOW}WARN${RESET}   $*"; warnings=$((warnings + 1)); }
info()  { echo "         $*"; }
section() { echo; echo "${BOLD}== $* ==${RESET}"; }

# Reads the "LEVEL<tab>message" lines returned by the Python snippets
show() {
  local level msg
  while IFS=$'\t' read -r level msg; do
    case "$level" in
      OK)    ok "$msg" ;;
      FAIL)  fail "$msg" ;;
      WARN)  warn "$msg" ;;
      *)     info "$msg" ;;
    esac
  done
}

# ---------------------------------------------------------------- configuration
EVOLUTION_URL=""; EVOLUTION_KEY=""; GROUPS_LIST=""; ALERT_TEMPERATURE=""
if [ -r "$CONF" ]; then
  # shellcheck source=/dev/null
  . "$CONF"
fi
if [ -n "$EVOLUTION_URL" ]; then
  BASE="${EVOLUTION_URL%%/message/*}"     # http://localhost:8090/message/sendText/Zabbix
  INST="${EVOLUTION_URL##*/}"
else
  BASE="http://localhost:8090"
  INST="Zabbix"
fi
KEY="$EVOLUTION_KEY"
if [ -z "$KEY" ] && [ -r "$EVO_ENV" ]; then
  KEY=$(grep -E '^API_KEY=' "$EVO_ENV" | head -n1 | cut -d= -f2- | tr -d "\"'")
fi

echo "${BOLD}Alert check - $(date '+%d/%m/%Y %H:%M')${RESET}"
info "Evolution: $BASE  |  instance: $INST"

# ---------------------------------------------------------------- Evolution
section "Evolution"
if ! command -v docker >/dev/null 2>&1; then
  fail "docker not found on this server"
else
  for c in evolution_api evolution_postgres; do
    st=$(docker ps -a --filter "name=^${c}\$" --format '{{.Status}}' 2>/dev/null | head -n1)
    case "$st" in
      Up*Restarting*|Restarting*) fail "container $c keeps restarting ($st). See: docker logs --tail 50 $c" ;;
      Up*) ok "container $c running ($st)" ;;
      "")  fail "container $c does not exist. Run: cd /opt/evolution && docker compose up -d" ;;
      *)   fail "container $c stopped ($st). Run: cd /opt/evolution && docker compose up -d" ;;
    esac
  done
fi

code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "$BASE/")
if [ "$code" = 200 ]; then
  ok "API responding at $BASE"
else
  fail "API not responding at $BASE (HTTP $code)"
fi

# If the URL is localhost, also check the network IP (the one used by Zabbix)
host_url=$(printf '%s' "$BASE" | sed -E 's#^https?://##; s#[:/].*##')
port=$(printf '%s' "$BASE" | sed -nE 's#^https?://[^:/]+:([0-9]+).*#\1#p')
net_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
if [ "$code" = 200 ] && [ -n "$net_ip" ] && [ -n "$port" ] \
   && { [ "$host_url" = localhost ] || [ "$host_url" = 127.0.0.1 ]; }; then
  c2=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "http://$net_ip:$port/")
  if [ "$c2" = 200 ]; then
    ok "API reachable from the network at http://$net_ip:$port"
  else
    warn "API only responds on localhost; another machine (Zabbix) cannot reach http://$net_ip:$port (HTTP $c2)"
  fi
fi

if command -v docker >/dev/null 2>&1; then
  errors=$(docker logs --since 1h evolution_api 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -iE '\berror\b')
  n=$(printf '%s' "$errors" | grep -c . || true)
  if [ "$n" -gt 0 ]; then
    warn "$n error line(s) in the Evolution log in the last hour. Latest:"
    printf '%s\n' "$errors" | tail -n 3 | cut -c1-160 | while IFS= read -r l; do info "$l"; done
  else
    ok "no errors in the Evolution log in the last hour"
  fi
fi

# ---------------------------------------------------------------- WhatsApp
section "WhatsApp"
NUMBER_GROUPS=""
if [ -z "$KEY" ]; then
  fail "Evolution key not found (EVOLUTION_KEY in $CONF or API_KEY in $EVO_ENV)"
else
  resp=$(curl -s -m 15 -H "apikey: $KEY" "$BASE/instance/connectionState/$INST")
  state=$(printf '%s' "$resp" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print((d.get("instance") or {}).get("state") or d.get("state") or "?")
except Exception:
    print("?")
')
  case "$state" in
    open)
      ok "WhatsApp connected (instance $INST)"
      curl -s -m 15 -H "apikey: $KEY" "$BASE/instance/fetchInstances?instanceName=$INST" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    i = d[0] if isinstance(d, list) and d else d
    i = i.get("instance", i) if isinstance(i, dict) else {}
    num = str(i.get("ownerJid") or i.get("owner") or "").split("@")[0]
    name = i.get("profileName") or ""
    if num or name:
        print("INFO\tNumber: " + num + ("  (" + name + ")" if name else ""))
except Exception:
    pass
' | show
      ;;
    close|connecting)
      fail "WhatsApp DISCONNECTED (state: $state). Scan the QR code again at http://${net_ip:-IP}:${port:-8090}/manager"
      ;;
    *)
      if printf '%s' "$resp" | grep -qiE 'unauthorized|401'; then
        fail "Evolution refused the key (check EVOLUTION_KEY in $CONF)"
      elif printf '%s' "$resp" | grep -qiE 'not found|does not exist|404'; then
        fail "instance \"$INST\" does not exist in Evolution (case-sensitive)"
      else
        fail "could not get the WhatsApp state: $(printf '%s' "$resp" | head -c 150)"
      fi
      ;;
  esac

  if [ "$state" = open ]; then
    groups_json=$(curl -s -m 40 -H "apikey: $KEY" "$BASE/group/fetchAllGroups/$INST?getParticipants=false")
    NUMBER_GROUPS=$(printf '%s' "$groups_json" | python3 -c '
import json, sys
try:
    for g in json.load(sys.stdin):
        print(g.get("id", ""))
except Exception:
    pass
')
    if [ -z "$GROUPS_LIST" ]; then
      warn "no groups in GROUPS_LIST in $CONF (temperature alerts go to nobody)"
    fi
    for g in $GROUPS_LIST; do
      name=$(printf '%s' "$groups_json" | python3 -c '
import json, sys
try:
    for x in json.load(sys.stdin):
        if x.get("id") == sys.argv[1]:
            print(x.get("subject") or "(no name)")
except Exception:
    pass
' "$g")
      if [ -n "$name" ]; then
        ok "is in the group \"$name\" ($g)"
      elif [ -z "$NUMBER_GROUPS" ]; then
        warn "could not list the groups to check $g"
      else
        fail "the number is NOT in the group $g (used by the temperature alerts)"
      fi
    done
  fi
fi

# ---------------------------------------------------------------- Temperature
section "Data center temperature"
if [ ! -r "$CONF" ]; then
  fail "$CONF does not exist"
fi
if [ -f "$CRON" ]; then
  ok "cron installed ($CRON)"
else
  fail "cron not installed: the script does not run by itself. Run: cp temp-alert.cron $CRON"
fi

last=$(journalctl -t temp-alert -n 1 -o short-unix --no-pager -q 2>/dev/null | awk '{print int($1)}')
if [ -z "$last" ]; then
  fail "no temp-alert entries in the log (journalctl -t temp-alert)"
else
  age=$(( $(date +%s) - last ))
  if [ "$age" -le 180 ]; then
    ok "ran ${age}s ago"
  else
    fail "last run $((age / 60)) min ago (should be every minute)"
  fi
  info "last line: $(journalctl -t temp-alert -n 1 -o cat --no-pager -q 2>/dev/null | tail -n1 | cut -c1-120)"
fi

send_errors=$(journalctl -t temp-alert --since "-24h" -o cat --no-pager -q 2>/dev/null | grep -c 'ERROR sending' || true)
sensor_failures=$(journalctl -t temp-alert --since "-1h" -o cat --no-pager -q 2>/dev/null | grep -c 'Failed to read the sensor' || true)
[ "$send_errors" -gt 0 ] && warn "$send_errors WhatsApp sending error(s) in the last 24 h"
[ "$sensor_failures" -gt 0 ] && warn "$sensor_failures sensor reading failure(s) in the last hour"

temp_script=$(command -v temp-alert.sh || echo /usr/local/bin/temp-alert.sh)
if [ -x "$temp_script" ]; then
  output=$(timeout 60 "$temp_script" --test 2>&1)
  if [ $? -eq 0 ]; then
    ok "sensor reading now: $(printf '%s' "$output" | head -n1)"
    temp=$(printf '%s' "$output" | sed -nE 's/.*Temperature: *(-?[0-9]+([.,][0-9]+)?).*/\1/p' | head -n1 | tr ',' '.')
    if [ -n "$temp" ] && [ -n "$ALERT_TEMPERATURE" ] \
       && awk -v t="$temp" -v l="$ALERT_TEMPERATURE" 'BEGIN { exit !(t >= l) }'; then
      warn "temperature ABOVE the limit now ($temp °C, limit $ALERT_TEMPERATURE °C)"
    fi
    printf '%s' "$output" | grep -q 'Flood: YES' && warn "sensor reporting FLOOD now"
    printf '%s' "$output" | grep -q 'Gas: YES' && warn "sensor reporting GAS now"
  else
    fail "could not read the sensor: $(printf '%s' "$output" | head -n1)"
  fi
else
  fail "temp-alert.sh not found in /usr/local/bin"
fi

# ---------------------------------------------------------------- Zabbix
section "Zabbix -> WhatsApp"
ZBX_URL="${1:-}"
if [ -z "$ZBX_URL" ] && [ -t 0 ]; then
  read -rp "  Zabbix URL (e.g. http://192.168.x.x/zabbix) or Enter to skip: " ZBX_URL
fi
if [ -z "$ZBX_URL" ]; then
  info "skipped. To check manually: Zabbix > Reports > Action log"
else
  ZBX_URL="${ZBX_URL%/}"
  case "$ZBX_URL" in
    *api_jsonrpc.php) ;;
    *) ZBX_URL="$ZBX_URL/api_jsonrpc.php" ;;
  esac
  ZBX_TOKEN="${ZBX_TOKEN:-}"
  if [ -z "$ZBX_TOKEN" ] && [ -t 0 ]; then
    read -rsp "  Zabbix API token (not shown on screen): " ZBX_TOKEN
    echo
  fi
  if [ -z "$ZBX_TOKEN" ]; then
    warn "no token, Zabbix skipped"
  else
    ZBX_TOKEN="$ZBX_TOKEN" NUMBER_GROUPS_ENV="$NUMBER_GROUPS" python3 -c '
import json, os, sys, time, urllib.request

url = sys.argv[1]
tok = os.environ.get("ZBX_TOKEN", "")
number_groups = set(os.environ.get("NUMBER_GROUPS_ENV", "").split())
mode = [None]

def p(level, msg):
    print(level + "\t" + msg)

def post(body, headers):
    h = {"Content-Type": "application/json-rpc"}
    h.update(headers)
    req = urllib.request.Request(url, json.dumps(body).encode(), h)
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)

def call(method, params):
    # 6.4+ accepts the token in the header; 6.0 only in the "auth" field
    last = {}
    for m in ([mode[0]] if mode[0] else ["bearer", "auth"]):
        body = {"jsonrpc": "2.0", "method": method, "params": params, "id": 1}
        h = {}
        if m == "bearer":
            h["Authorization"] = "Bearer " + tok
        else:
            body["auth"] = tok
        d = post(body, h)
        if "error" in d:
            last = d["error"]
            continue
        mode[0] = m
        return d["result"]
    raise RuntimeError(str(last.get("data") or last.get("message") or "unknown error"))

try:
    v = post({"jsonrpc": "2.0", "method": "apiinfo.version", "params": [], "id": 1}, {}).get("result")
    p("OK", "Zabbix responding (version " + str(v) + ")")
except Exception as e:
    p("FAIL", "could not reach " + url + ": " + str(e))
    sys.exit()

try:
    alerts = call("alert.get", {
        "output": ["clock", "status", "error", "sendto", "subject"],
        "selectMediatypes": ["name"],
        "filter": {"alerttype": 0},
        "time_from": int(time.time()) - 7 * 86400,
        "sortfield": "clock", "sortorder": "DESC", "limit": 500})
except Exception as e:
    p("FAIL", "the token did not work: " + str(e))
    sys.exit()

def media(a):
    m = a.get("mediatypes") or []
    return m[0].get("name", "") if m else ""

wa = [a for a in alerts if "whats" in media(a).lower()]
if not wa and alerts:
    p("WARN", "no message whose media type name contains \"WhatsApp\"; showing all")
    wa = alerts
if not wa:
    p("WARN", "no Zabbix messages in the last 7 days. Normal if nothing went down; otherwise check the action and the user media")
    p("INFO", "(the token user only sees hosts in groups it has permission for)")
    sys.exit()

now = time.time()
names = {"0": "not sent", "1": "sent", "2": "FAILED", "3": "queued"}
sent = [a for a in wa if a["status"] == "1"]
failed = [a for a in wa if a["status"] == "2"]
failed24 = [a for a in failed if now - int(a["clock"]) < 86400]
pending = [a for a in wa if a["status"] in ("0", "3")]

p("INFO", "last 7 days: " + str(len(sent)) + " sent, " + str(len(failed)) + " failed, " + str(len(pending)) + " queued")
if sent:
    h = (now - int(sent[0]["clock"])) / 3600
    p("OK", "last message sent " + ("%.0f min" % (h * 60) if h < 1 else "%.1f h" % h) + " ago")
if failed24:
    p("FAIL", str(len(failed24)) + " message(s) failed in the last 24 h. Last error: " + (failed24[0].get("error") or "?")[:150])
elif failed:
    p("WARN", str(len(failed)) + " failure(s) in the last 7 days (none in the last 24 h)")
if pending:
    p("WARN", str(len(pending)) + " message(s) still queued (Zabbix is retrying)")

if number_groups:
    for g in sorted({a.get("sendto", "") for a in wa}):
        if g.endswith("@g.us") and g not in number_groups:
            p("FAIL", "Zabbix sends to the group " + g + ", but the number is not in it")

p("INFO", "latest messages:")
for a in wa[:6]:
    when = time.strftime("%d/%m %H:%M", time.localtime(int(a["clock"])))
    line = "  " + when + "  " + names.get(a["status"], a["status"]).ljust(11) + " " + (a.get("subject") or "")[:60]
    if a["status"] == "2" and a.get("error"):
        line += "  -> " + a["error"][:80]
    p("INFO", line)
' "$ZBX_URL" | show
    unset ZBX_TOKEN
  fi
fi

# ---------------------------------------------------------------- summary
section "Summary"
if [ "$problems" -eq 0 ] && [ "$warnings" -eq 0 ]; then
  ok "everything is fine"
elif [ "$problems" -eq 0 ]; then
  echo "  ${YELLOW}working, but with $warnings warning(s)${RESET}. See the WARN lines above."
else
  echo "  ${RED}$problems problem(s)${RESET} and $warnings warning(s). See the FAIL lines above."
fi
[ "$problems" -eq 0 ]
