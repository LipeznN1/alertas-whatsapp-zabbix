#!/bin/bash
# Confere se os alertas estao funcionando:
#   - Evolution (containers e API)
#   - WhatsApp conectado e dentro dos grupos
#   - temperatura do data center (cron rodando e leitura do sensor)
#   - Zabbix mandando as mensagens (opcional, pede a URL e um token de API)
#
# Roda no servidor da Evolution. Nao muda nada e nao manda mensagem.
#
# Uso:
#   sudo bash checar-alertas.sh                         pergunta a URL do Zabbix (Enter pula)
#   sudo bash checar-alertas.sh http://IP/zabbix        ja passa a URL, so pergunta o token

set -u
shopt -s lastpipe   # para a contagem de falhas funcionar dentro dos "| mostrar"

if [ "$(id -u)" -ne 0 ]; then
  echo "Rode com sudo: sudo bash $0 $*"
  exit 1
fi

CONF="${TEMP_ALERTA_CONF:-/etc/temp-alerta.conf}"
EVO_ENV="${EVO_ENV:-/opt/evolution/.env}"
CRON=/etc/cron.d/temp-alerta
problemas=0
avisos=0

if [ -t 1 ]; then
  VERDE=$'\e[32m'; VERM=$'\e[31m'; AMAR=$'\e[33m'; NEG=$'\e[1m'; FIM=$'\e[0m'
else
  VERDE=""; VERM=""; AMAR=""; NEG=""; FIM=""
fi
ok()    { echo "  ${VERDE}OK${FIM}     $*"; }
falha() { echo "  ${VERM}FALHA${FIM}  $*"; problemas=$((problemas + 1)); }
aviso() { echo "  ${AMAR}AVISO${FIM}  $*"; avisos=$((avisos + 1)); }
info()  { echo "         $*"; }
secao() { echo; echo "${NEG}== $* ==${FIM}"; }

# Le as linhas "NIVEL<tab>mensagem" que os trechos em python devolvem
mostrar() {
  local nivel msg
  while IFS=$'\t' read -r nivel msg; do
    case "$nivel" in
      OK)    ok "$msg" ;;
      FALHA) falha "$msg" ;;
      AVISO) aviso "$msg" ;;
      *)     info "$msg" ;;
    esac
  done
}

# ---------------------------------------------------------------- configuracao
EVOLUTION_URL=""; EVOLUTION_KEY=""; GRUPOS=""; TEMPERATURA_ALERTA=""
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

echo "${NEG}Checagem dos alertas - $(date '+%d/%m/%Y %H:%M')${FIM}"
info "Evolution: $BASE  |  instancia: $INST"

# ---------------------------------------------------------------- Evolution
secao "Evolution"
if ! command -v docker >/dev/null 2>&1; then
  falha "docker nao encontrado neste servidor"
else
  for c in evolution_api evolution_postgres; do
    st=$(docker ps -a --filter "name=^${c}\$" --format '{{.Status}}' 2>/dev/null | head -n1)
    case "$st" in
      Up*Restarting*|Restarting*) falha "container $c reiniciando sem parar ($st). Veja: docker logs --tail 50 $c" ;;
      Up*) ok "container $c rodando ($st)" ;;
      "")  falha "container $c nao existe. Rode: cd /opt/evolution && docker compose up -d" ;;
      *)   falha "container $c parado ($st). Rode: cd /opt/evolution && docker compose up -d" ;;
    esac
  done
fi

codigo=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "$BASE/")
if [ "$codigo" = 200 ]; then
  ok "API respondendo em $BASE"
else
  falha "API nao responde em $BASE (HTTP $codigo)"
fi

# Se a URL e localhost, ve se responde tambem pelo IP da rede (e por ele que o Zabbix chama)
host_url=$(printf '%s' "$BASE" | sed -E 's#^https?://##; s#[:/].*##')
porta=$(printf '%s' "$BASE" | sed -nE 's#^https?://[^:/]+:([0-9]+).*#\1#p')
ip_rede=$(hostname -I 2>/dev/null | awk '{print $1}')
if [ "$codigo" = 200 ] && [ -n "$ip_rede" ] && [ -n "$porta" ] \
   && { [ "$host_url" = localhost ] || [ "$host_url" = 127.0.0.1 ]; }; then
  c2=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "http://$ip_rede:$porta/")
  if [ "$c2" = 200 ]; then
    ok "API acessivel pela rede em http://$ip_rede:$porta"
  else
    aviso "API so responde no localhost; outra maquina (Zabbix) nao alcanca http://$ip_rede:$porta (HTTP $c2)"
  fi
fi

if command -v docker >/dev/null 2>&1; then
  erros=$(docker logs --since 1h evolution_api 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -iE '\berror\b')
  n=$(printf '%s' "$erros" | grep -c . || true)
  if [ "$n" -gt 0 ]; then
    aviso "$n linha(s) de erro no log da Evolution na ultima hora. As ultimas:"
    printf '%s\n' "$erros" | tail -n 3 | cut -c1-160 | while IFS= read -r l; do info "$l"; done
  else
    ok "sem erros no log da Evolution na ultima hora"
  fi
fi

# ---------------------------------------------------------------- WhatsApp
secao "WhatsApp"
GRUPOS_DO_NUMERO=""
if [ -z "$KEY" ]; then
  falha "nao achei a chave da Evolution (EVOLUTION_KEY em $CONF ou API_KEY em $EVO_ENV)"
else
  resp=$(curl -s -m 15 -H "apikey: $KEY" "$BASE/instance/connectionState/$INST")
  estado=$(printf '%s' "$resp" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print((d.get("instance") or {}).get("state") or d.get("state") or "?")
except Exception:
    print("?")
')
  case "$estado" in
    open)
      ok "WhatsApp conectado (instancia $INST)"
      curl -s -m 15 -H "apikey: $KEY" "$BASE/instance/fetchInstances?instanceName=$INST" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    i = d[0] if isinstance(d, list) and d else d
    i = i.get("instance", i) if isinstance(i, dict) else {}
    num = str(i.get("ownerJid") or i.get("owner") or "").split("@")[0]
    nome = i.get("profileName") or ""
    if num or nome:
        print("INFO\tNumero: " + num + ("  (" + nome + ")" if nome else ""))
except Exception:
    pass
' | mostrar
      ;;
    close|connecting)
      falha "WhatsApp DESCONECTADO (estado: $estado). Leia o QR Code de novo em http://${ip_rede:-IP}:${porta:-8090}/manager"
      ;;
    *)
      if printf '%s' "$resp" | grep -qiE 'unauthorized|401'; then
        falha "a Evolution recusou a chave (confira EVOLUTION_KEY em $CONF)"
      elif printf '%s' "$resp" | grep -qiE 'not found|does not exist|404'; then
        falha "instancia \"$INST\" nao existe na Evolution (maiuscula/minuscula importa)"
      else
        falha "nao consegui o estado do WhatsApp: $(printf '%s' "$resp" | head -c 150)"
      fi
      ;;
  esac

  if [ "$estado" = open ]; then
    grupos_json=$(curl -s -m 40 -H "apikey: $KEY" "$BASE/group/fetchAllGroups/$INST?getParticipants=false")
    GRUPOS_DO_NUMERO=$(printf '%s' "$grupos_json" | python3 -c '
import json, sys
try:
    for g in json.load(sys.stdin):
        print(g.get("id", ""))
except Exception:
    pass
')
    if [ -z "$GRUPOS" ]; then
      aviso "nenhum grupo em GRUPOS no $CONF (a temperatura nao manda para ninguem)"
    fi
    for g in $GRUPOS; do
      nome=$(printf '%s' "$grupos_json" | python3 -c '
import json, sys
try:
    for x in json.load(sys.stdin):
        if x.get("id") == sys.argv[1]:
            print(x.get("subject") or "(sem nome)")
except Exception:
    pass
' "$g")
      if [ -n "$nome" ]; then
        ok "esta no grupo \"$nome\" ($g)"
      elif [ -z "$GRUPOS_DO_NUMERO" ]; then
        aviso "nao consegui listar os grupos para conferir $g"
      else
        falha "o numero NAO esta no grupo $g (usado pela temperatura)"
      fi
    done
  fi
fi

# ---------------------------------------------------------------- Temperatura
secao "Temperatura do data center"
if [ ! -r "$CONF" ]; then
  falha "$CONF nao existe"
fi
if [ -f "$CRON" ]; then
  ok "cron instalado ($CRON)"
else
  falha "cron nao instalado: o script nao roda sozinho. Rode: cp temp-alerta.cron $CRON"
fi

ultima=$(journalctl -t temp-alerta -n 1 -o short-unix --no-pager -q 2>/dev/null | awk '{print int($1)}')
if [ -z "$ultima" ]; then
  falha "nenhum registro do temp-alerta no log (journalctl -t temp-alerta)"
else
  idade=$(( $(date +%s) - ultima ))
  if [ "$idade" -le 180 ]; then
    ok "rodou ha ${idade}s"
  else
    falha "ultima execucao ha $((idade / 60)) min (devia ser a cada minuto)"
  fi
  info "ultima linha: $(journalctl -t temp-alerta -n 1 -o cat --no-pager -q 2>/dev/null | tail -n1 | cut -c1-120)"
fi

erros_envio=$(journalctl -t temp-alerta --since "-24h" -o cat --no-pager -q 2>/dev/null | grep -c 'ERRO ao enviar' || true)
falhas_sensor=$(journalctl -t temp-alerta --since "-1h" -o cat --no-pager -q 2>/dev/null | grep -c 'Falha ao ler o sensor' || true)
[ "$erros_envio" -gt 0 ] && aviso "$erros_envio erro(s) de envio para o WhatsApp nas ultimas 24h"
[ "$falhas_sensor" -gt 0 ] && aviso "$falhas_sensor falha(s) de leitura do sensor na ultima hora"

script_temp=$(command -v temp-alerta.sh || echo /usr/local/bin/temp-alerta.sh)
if [ -x "$script_temp" ]; then
  saida=$(timeout 60 "$script_temp" --teste 2>&1)
  if [ $? -eq 0 ]; then
    ok "sensor lido agora: $(printf '%s' "$saida" | head -n1)"
    temp=$(printf '%s' "$saida" | sed -nE 's/.*Temperatura: *(-?[0-9]+([.,][0-9]+)?).*/\1/p' | head -n1 | tr ',' '.')
    if [ -n "$temp" ] && [ -n "$TEMPERATURA_ALERTA" ] \
       && awk -v t="$temp" -v l="$TEMPERATURA_ALERTA" 'BEGIN { exit !(t >= l) }'; then
      aviso "temperatura ACIMA do limite agora ($temp °C, limite $TEMPERATURA_ALERTA °C)"
    fi
    printf '%s' "$saida" | grep -q 'Alagamento: SIM' && aviso "sensor marcando ALAGAMENTO agora"
    printf '%s' "$saida" | grep -q 'Gas: SIM' && aviso "sensor marcando GAS agora"
  else
    falha "nao consegui ler o sensor: $(printf '%s' "$saida" | head -n1)"
  fi
else
  falha "temp-alerta.sh nao encontrado em /usr/local/bin"
fi

# ---------------------------------------------------------------- Alerta Infra (so se instalado)
if [ -f /etc/systemd/system/temp-alerta-web.service ] || [ -f /etc/systemd/system/evo-painel.service ]; then
  secao "Alerta Infra (servicos para os PCs)"
  for s in temp-alerta-web evo-painel; do
    if systemctl is-active --quiet "$s"; then
      ok "servico $s rodando"
    else
      falha "servico $s parado. Veja: journalctl -u $s -n 30"
    fi
  done
  for arq in status.json evo/evolution.json; do
    curl -s -m 10 "http://localhost:8091/$arq" | python3 -c '
import json, sys, time
arq = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception:
    print("FALHA\tnao consegui ler http://localhost:8091/" + arq)
    sys.exit()
idade = int(time.time()) - int(d.get("atualizado") or 0)
limite = 180 if arq == "status.json" else 150
if idade > limite:
    print("FALHA\t" + arq + " parado: atualizado ha " + str(idade // 60) + " min")
else:
    extra = ""
    if "estado" in d:
        extra = " (WhatsApp: " + str(d.get("estado")) + ", " + str(len(d.get("mensagens") or [])) + " mensagens guardadas)"
    print("OK\t" + arq + " atualizado ha " + str(idade) + "s" + extra)
' "$arq" | mostrar
  done
fi

# ---------------------------------------------------------------- Zabbix
secao "Zabbix -> WhatsApp"
ZBX_URL="${1:-}"
if [ -z "$ZBX_URL" ] && [ -t 0 ]; then
  read -rp "  URL do Zabbix (ex.: http://192.168.x.x/zabbix) ou Enter para pular: " ZBX_URL
fi
if [ -z "$ZBX_URL" ]; then
  info "pulado. Pra conferir na mao: Zabbix > Relatorios > Registro de acoes"
else
  ZBX_URL="${ZBX_URL%/}"
  case "$ZBX_URL" in
    *api_jsonrpc.php) ;;
    *) ZBX_URL="$ZBX_URL/api_jsonrpc.php" ;;
  esac
  ZBX_TOKEN="${ZBX_TOKEN:-}"
  if [ -z "$ZBX_TOKEN" ] && [ -t 0 ]; then
    read -rsp "  Token de API do Zabbix (nao aparece na tela): " ZBX_TOKEN
    echo
  fi
  if [ -z "$ZBX_TOKEN" ]; then
    aviso "sem token, pulei o Zabbix"
  else
    ZBX_TOKEN="$ZBX_TOKEN" GRUPOS_NUM="$GRUPOS_DO_NUMERO" python3 -c '
import json, os, sys, time, urllib.request

url = sys.argv[1]
tok = os.environ.get("ZBX_TOKEN", "")
grupos_num = set(os.environ.get("GRUPOS_NUM", "").split())
modo = [None]

def p(nivel, msg):
    print(nivel + "\t" + msg)

def post(corpo, headers):
    h = {"Content-Type": "application/json-rpc"}
    h.update(headers)
    req = urllib.request.Request(url, json.dumps(corpo).encode(), h)
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)

def chamar(metodo, params):
    # 6.4+ aceita o token no cabecalho; 6.0 so no campo "auth"
    ultimo = {}
    for m in ([modo[0]] if modo[0] else ["bearer", "auth"]):
        corpo = {"jsonrpc": "2.0", "method": metodo, "params": params, "id": 1}
        h = {}
        if m == "bearer":
            h["Authorization"] = "Bearer " + tok
        else:
            corpo["auth"] = tok
        d = post(corpo, h)
        if "error" in d:
            ultimo = d["error"]
            continue
        modo[0] = m
        return d["result"]
    raise RuntimeError(str(ultimo.get("data") or ultimo.get("message") or "erro desconhecido"))

try:
    v = post({"jsonrpc": "2.0", "method": "apiinfo.version", "params": [], "id": 1}, {}).get("result")
    p("OK", "Zabbix respondendo (versao " + str(v) + ")")
except Exception as e:
    p("FALHA", "nao consegui falar com " + url + ": " + str(e))
    sys.exit()

try:
    alertas = chamar("alert.get", {
        "output": ["clock", "status", "error", "sendto", "subject"],
        "selectMediatypes": ["name"],
        "filter": {"alerttype": 0},
        "time_from": int(time.time()) - 7 * 86400,
        "sortfield": "clock", "sortorder": "DESC", "limit": 500})
except Exception as e:
    p("FALHA", "o token nao funcionou: " + str(e))
    sys.exit()

def midia(a):
    m = a.get("mediatypes") or []
    return m[0].get("name", "") if m else ""

zap = [a for a in alertas if "whats" in midia(a).lower()]
if not zap and alertas:
    p("AVISO", "nenhuma mensagem com tipo de midia \"WhatsApp\" no nome; mostrando todas")
    zap = alertas
if not zap:
    p("AVISO", "nenhuma mensagem do Zabbix nos ultimos 7 dias. Normal se nada caiu; se caiu, confira a acao e a midia do usuario")
    p("INFO", "(o usuario do token so enxerga os hosts dos grupos em que tem permissao)")
    sys.exit()

agora = time.time()
nomes = {"0": "nao enviado", "1": "enviado", "2": "FALHOU", "3": "na fila"}
env = [a for a in zap if a["status"] == "1"]
falhou = [a for a in zap if a["status"] == "2"]
falhou24 = [a for a in falhou if agora - int(a["clock"]) < 86400]
pend = [a for a in zap if a["status"] in ("0", "3")]

p("INFO", "ultimos 7 dias: " + str(len(env)) + " enviada(s), " + str(len(falhou)) + " com falha, " + str(len(pend)) + " na fila")
if env:
    h = (agora - int(env[0]["clock"])) / 3600
    p("OK", "ultima mensagem enviada ha " + ("%.0f min" % (h * 60) if h < 1 else "%.1f h" % h))
if falhou24:
    p("FALHA", str(len(falhou24)) + " mensagem(ns) falharam nas ultimas 24h. Ultimo erro: " + (falhou24[0].get("error") or "?")[:150])
elif falhou:
    p("AVISO", str(len(falhou)) + " falha(s) nos ultimos 7 dias (nenhuma nas ultimas 24h)")
if pend:
    p("AVISO", str(len(pend)) + " mensagem(ns) ainda na fila (o Zabbix esta tentando de novo)")

if grupos_num:
    for g in sorted({a.get("sendto", "") for a in zap}):
        if g.endswith("@g.us") and g not in grupos_num:
            p("FALHA", "o Zabbix manda para o grupo " + g + ", mas o numero nao esta nele")

p("INFO", "ultimas mensagens:")
for a in zap[:6]:
    quando = time.strftime("%d/%m %H:%M", time.localtime(int(a["clock"])))
    linha = "  " + quando + "  " + nomes.get(a["status"], a["status"]).ljust(11) + " " + (a.get("subject") or "")[:60]
    if a["status"] == "2" and a.get("error"):
        linha += "  -> " + a["error"][:80]
    p("INFO", linha)
' "$ZBX_URL" | mostrar
    unset ZBX_TOKEN
  fi
fi

# ---------------------------------------------------------------- resumo
secao "Resumo"
if [ "$problemas" -eq 0 ] && [ "$avisos" -eq 0 ]; then
  ok "tudo certo"
elif [ "$problemas" -eq 0 ]; then
  echo "  ${AMAR}funcionando, mas com $avisos aviso(s)${FIM}. Veja as linhas AVISO acima."
else
  echo "  ${VERM}$problemas problema(s)${FIM} e $avisos aviso(s). Veja as linhas FALHA acima."
fi
[ "$problemas" -eq 0 ]
