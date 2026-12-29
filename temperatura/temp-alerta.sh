#!/bin/bash
# Alerta do data center pelo WhatsApp (Evolution API)
#
# Le o /home/pi/Hit.txt do Raspberry Pi do sensor HIT por SSH (o mesmo
# arquivo que o dashboard le) e avisa: temperatura alta, alagamento, gas
# e falta de leitura. Nao mexe em nada na maquina do dashboard.
#
# Uso:
#   temp-alerta.sh                 roda normalmente (cron, a cada minuto)
#   temp-alerta.sh --teste         so mostra a leitura, nao envia nada
#   temp-alerta.sh --enviar-teste  manda uma mensagem de teste nos grupos

set -u

CONF="${TEMP_ALERTA_CONF:-/etc/temp-alerta.conf}"
ESTADO_DIR="${TEMP_ALERTA_ESTADO:-/var/lib/temp-alerta}"

[ -r "$CONF" ] || { echo "Arquivo de configuracao $CONF nao encontrado"; exit 1; }
# shellcheck source=/dev/null
. "$CONF"

mkdir -p "$ESTADO_DIR/publico"

log() {
  command -v logger >/dev/null 2>&1 && logger -t temp-alerta "$*"
  [ -t 1 ] && echo "$*"
  return 0
}

ler_arquivo() { cat "$ESTADO_DIR/$1" 2>/dev/null || echo "$2"; }
gravar()      { echo "$2" > "$ESTADO_DIR/$1"; }

# Pega o valor de um campo do JSON do Hit.txt (ex.: campo Temp)
campo() {
  printf '%s' "$JSON" | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"?[^\",}]*" | head -n1 \
    | sed -E 's/^[^:]*:[[:space:]]*"?//; s/[[:space:]]+$//'
}

# Le o Hit.txt do Pi. Preenche TEMP, UMID, ALAG e GAS (ALAG/GAS: 1 = alarme, 0 = normal)
ler_sensor() {
  local ssh_cmd=(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -p "$PI_PORTA")
  if [ -n "$PI_SENHA" ]; then
    ssh_cmd=(sshpass -p "$PI_SENHA" "${ssh_cmd[@]}")
  else
    ssh_cmd+=(-o BatchMode=yes)
  fi
  JSON=$(timeout 30 "${ssh_cmd[@]}" "$PI_USUARIO@$PI_IP" "cat '$PI_ARQUIVO'" 2>/dev/null) || return 1

  TEMP=$(campo Temp | tr ',' '.')
  [[ "$TEMP" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || return 1
  UMID=$(campo Umid); [ -n "$UMID" ] || UMID="?"
  local a g
  a=$(campo Alag); [ -n "$a" ] || a=0
  g=$(campo Gas);  [ -n "$g" ] || g=1
  if [ "$a" = "0" ]; then ALAG=0; else ALAG=1; fi   # mesma logica do dashboard: 0 = normal
  if [ "$g" = "1" ]; then GAS=0;  else GAS=1;  fi   # mesma logica do dashboard: 1 = normal
  return 0
}

# Manda o texto para todos os grupos. Use \n no texto para quebrar linha.
# Retorna erro se algum grupo falhar (assim o script tenta de novo no proximo minuto).
enviar() {
  local texto="$1\n$(date '+%d/%m/%Y %H:%M')" grupo json codigo ok=0
  for grupo in $GRUPOS; do
    json=$(printf '{"number":"%s","text":"%s"}' "$grupo" "$texto")
    codigo=$(curl -s -o /dev/null -w '%{http_code}' -m 20 -X POST "$EVOLUTION_URL" \
               -H 'Content-Type: application/json' -H "apikey: $EVOLUTION_KEY" -d "$json")
    case "$codigo" in
      2??) log "Mensagem enviada para $grupo" ;;
      *)   log "ERRO ao enviar para $grupo (HTTP $codigo)"; ok=1 ;;
    esac
  done
  return $ok
}

sim_nao() { [ "$1" = 1 ] && echo "SIM" || echo "nao"; }

eh_numero() { [[ "$1" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; }

# Grava publico/status.json, que o programa Alerta Infra dos computadores le
# (servido na porta 8091 pelo temp-alerta-web.service). Uso: publicar true|false
publicar() {
  local ok="$1" t=null u=null a=0 g=0 sl=0 tmp="$ESTADO_DIR/publico/.status.tmp"
  if [ "$ok" = true ]; then
    t="$TEMP"; a="$ALAG"; g="$GAS"
    u=$(printf '%s' "$UMID" | tr ',' '.'); eh_numero "$u" || u=null
  elif [ "$(ler_arquivo falhas 0)" -ge "$FALHAS_PARA_ALERTA" ]; then
    sl=1
  fi
  printf '{"atualizado":%s,"leitura_ok":%s,"temp":%s,"umid":%s,"limite":%s,"temp_alta":%s,"alagamento":%s,"gas":%s,"sem_leitura":%s}\n' \
    "$agora" "$ok" "$t" "$u" "$TEMPERATURA_ALERTA" "$(ler_arquivo painel_temp_alta 0)" "$a" "$g" "$sl" > "$tmp" \
    && mv -f "$tmp" "$ESTADO_DIR/publico/status.json"
}

case "${1:-}" in
  --teste)
    if ler_sensor; then
      echo "Temperatura: $TEMP °C | Umidade: $UMID% | Alagamento: $(sim_nao "$ALAG") | Gas: $(sim_nao "$GAS")"
      echo "Alerta acima de: $TEMPERATURA_ALERTA °C"
      exit 0
    fi
    echo "Nao consegui ler o $PI_ARQUIVO em $PI_IP. Teste o SSH na mao."
    exit 1
    ;;
  --enviar-teste)
    enviar "*🧪 Teste do alerta do data center*\n\nSe voce recebeu, o envio esta funcionando."
    exit $?
    ;;
esac

agora=$(date +%s)

# ---- Sem leitura do sensor ----
if ! ler_sensor; then
  falhas=$(( $(ler_arquivo falhas 0) + 1 ))
  gravar falhas "$falhas"
  log "Falha ao ler o sensor ($falhas seguidas)"
  if [ "$falhas" -ge "$FALHAS_PARA_ALERTA" ] && [ "$(ler_arquivo sem_leitura 0)" != 1 ]; then
    enviar "*⚠️ Sem leitura do sensor do data center*\n\nNao consigo ler o HIT ($PI_IP) ha $falhas minutos." \
      && gravar sem_leitura 1
  fi
  publicar false
  exit 0
fi
gravar falhas 0

if [ "$(ler_arquivo sem_leitura 0)" = 1 ]; then
  enviar "*🟢 Leitura do sensor voltou*\n\nTemperatura: $TEMP °C" && gravar sem_leitura 0
fi

# ---- Temperatura ----
# Alerta quando chega no TEMPERATURA_ALERTA e fica la por TEMPO_ALARME segundos.
# Depois disso, cada vez que passar da maior temperatura ja avisada em PASSO_AUMENTO
# (ex.: 0.1) manda outra mensagem. Se oscilar (24,3 -> 24,1 -> 24,3) nao repete:
# so avisa de novo quando passar de 24,3.
# As contas sao em decimos de grau (inteiros) para nao errar arredondamento.
decimos() { awk -v v="$1" 'BEGIN{ v += 0; printf "%d", (v < 0) ? v*10 - 0.5 : v*10 + 0.5 }'; }
fmt()     { awk -v d="$1" 'BEGIN{ s = sprintf("%.1f", d/10); sub(/\./, ",", s); print s }'; }

t10=$(decimos "$TEMP")
l10=$(decimos "$TEMPERATURA_ALERTA")
h10=$(decimos "$HISTERESE")
p10=$(decimos "${PASSO_AUMENTO:-0.1}")
[ "$t10" -ge "$l10" ] && acima=1 || acima=0
[ "$t10" -le $(( l10 - h10 )) ] && normalizou=1 || normalizou=0
temp_alta=$(ler_arquivo temp_alta 0)
maior10=$(ler_arquivo maior_avisada "$t10")
TEMP_BR=$(fmt "$t10")
LIMITE_BR=$(fmt "$l10")

if [ "$acima" = 1 ]; then
  alta_desde=$(ler_arquivo alta_desde 0)
  if [ "$alta_desde" = 0 ]; then alta_desde=$agora; gravar alta_desde "$agora"; fi

  if [ "$temp_alta" != 1 ]; then
    if [ $(( agora - alta_desde )) -ge "$TEMPO_ALARME" ]; then
      enviar "*🔴 Temperatura ALTA no data center*\n\nTemperatura: $TEMP_BR °C\nUmidade: $UMID%\nLimite: $LIMITE_BR °C" \
        && gravar temp_alta 1 && gravar ultimo_aviso "$agora" && gravar maior_avisada "$t10"
    fi
  elif [ "$p10" -gt 0 ] && [ "$t10" -ge $(( maior10 + p10 )) ]; then
    enviar "*🔺 Temperatura SUBINDO no data center*\n\nTemperatura: $TEMP_BR °C (+$(fmt $(( t10 - maior10 ))) °C)\nUmidade: $UMID%\nLimite: $LIMITE_BR °C" \
      && gravar ultimo_aviso "$agora" && gravar maior_avisada "$t10"
  elif [ "$LEMBRETE_MIN" -gt 0 ] && [ $(( agora - $(ler_arquivo ultimo_aviso 0) )) -ge $(( LEMBRETE_MIN * 60 )) ]; then
    enviar "*🔴 Temperatura continua ALTA*\n\nTemperatura: $TEMP_BR °C\nLimite: $LIMITE_BR °C" \
      && gravar ultimo_aviso "$agora"
  fi
else
  gravar alta_desde 0
  if [ "$temp_alta" = 1 ] && [ "$normalizou" = 1 ]; then
    enviar "*🟢 Temperatura normalizada*\n\nTemperatura: $TEMP_BR °C\nMaior temperatura: $(fmt "$maior10") °C" \
      && gravar temp_alta 0 && gravar maior_avisada 0
  fi
fi

# Estado para o programa dos computadores: mesma regra, mas nao depende do WhatsApp ter enviado
painel=$(ler_arquivo painel_temp_alta 0)
if [ "$acima" = 1 ] && [ $(( agora - $(ler_arquivo alta_desde "$agora") )) -ge "$TEMPO_ALARME" ]; then
  painel=1
elif [ "$normalizou" = 1 ]; then
  painel=0
fi
gravar painel_temp_alta "$painel"

# ---- Alagamento ----
if [ "$ALERTAR_ALAGAMENTO" = 1 ] && [ "$ALAG" != "$(ler_arquivo alagamento 0)" ]; then
  if [ "$ALAG" = 1 ]; then
    enviar "*🚨 ALAGAMENTO detectado no data center*" && gravar alagamento 1
  else
    enviar "*🟢 Alagamento normalizado*" && gravar alagamento 0
  fi
fi

# ---- Gas ----
if [ "$ALERTAR_GAS" = 1 ] && [ "$GAS" != "$(ler_arquivo gas 0)" ]; then
  if [ "$GAS" = 1 ]; then
    enviar "*🚨 GAS detectado no data center*" && gravar gas 1
  else
    enviar "*🟢 Gas normalizado*" && gravar gas 0
  fi
fi

publicar true
log "Temp: $TEMP °C | Umid: $UMID% | Alag: $ALAG | Gas: $GAS | temp_alta: $(ler_arquivo temp_alta 0)"
exit 0
