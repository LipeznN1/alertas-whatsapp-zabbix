#!/usr/bin/env python3
"""Ponte entre a Evolution API e o Alerta Infra dos computadores.

- Recebe os webhooks da Evolution (send.message e connection.update) na porta 8092.
  So aceita conexao do proprio servidor e da rede do Docker.
- A cada minuto pergunta para a Evolution se o WhatsApp esta conectado.
- Grava evolution.json (estado + ultimas mensagens enviadas aos grupos), que o
  temp-alerta-web serve na porta 8091 em /evo/evolution.json.

A chave da Evolution fica so no servidor: os computadores so leem o evolution.json.
"""
import ipaddress
import json
import os
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EVO_URL = os.environ.get("EVO_URL", "http://localhost:8090").rstrip("/")
INSTANCIA = os.environ.get("EVO_INSTANCIA", "Zabbix")
CHAVE = os.environ.get("API_KEY", "")
PORTA = int(os.environ.get("EVO_PAINEL_PORTA", "8092"))
SAIDA = os.environ.get("EVO_PAINEL_SAIDA", "/var/lib/temp-alerta/publico/evo/evolution.json")
INTERVALO = int(os.environ.get("EVO_PAINEL_INTERVALO", "60"))
MAX_MENSAGENS = 100

REDES_PERMITIDAS = [ipaddress.ip_network(r) for r in ("127.0.0.0/8", "172.16.0.0/12", "::1/128")]

trava = threading.Lock()
estado = {"atualizado": 0, "instancia": INSTANCIA, "estado": "desconhecido", "erro": None, "mensagens": []}


def log(msg):
    print(time.strftime("%d/%m %H:%M:%S"), msg, flush=True)


def gravar():
    # tudo dentro da trava: o webhook e a consulta de 1 em 1 minuto podem gravar ao mesmo tempo
    with trava:
        estado["atualizado"] = int(time.time())
        tmp = SAIDA + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(estado, f, ensure_ascii=False)
        os.replace(tmp, SAIDA)


def texto_da_mensagem(d):
    msg = d.get("message") or {}
    if isinstance(msg.get("conversation"), str):
        return msg["conversation"]
    for tipo in ("extendedTextMessage", "imageMessage", "videoMessage", "documentMessage"):
        parte = msg.get(tipo)
        if isinstance(parte, dict) and (parte.get("text") or parte.get("caption")):
            return parte.get("text") or parte.get("caption")
    return None


def tratar_evento(ev):
    if not isinstance(ev, dict):
        return
    if ev.get("instance") and ev.get("instance") != INSTANCIA:
        return
    nome = str(ev.get("event", "")).lower().replace("_", ".")
    data = ev.get("data") or {}

    if nome == "send.message":
        novas = 0
        for d in data if isinstance(data, list) else [data]:
            if not isinstance(d, dict):
                continue
            texto = texto_da_mensagem(d)
            if not texto:
                continue
            key = d.get("key") or {}
            mid = key.get("id") or str(time.time_ns())
            with trava:
                if any(m["id"] == mid for m in estado["mensagens"]):
                    continue
                estado["mensagens"].append({"id": mid, "ts": int(time.time()), "para": key.get("remoteJid", ""), "texto": texto})
                del estado["mensagens"][:-MAX_MENSAGENS]
            novas += 1
        if novas:
            log(f"{novas} mensagem(ns) enviada(s) registrada(s)")
            gravar()

    elif nome == "connection.update" and isinstance(data, dict) and data.get("state"):
        with trava:
            estado["estado"] = data["state"]
            estado["erro"] = None
        log(f"Conexao do WhatsApp: {data['state']}")
        gravar()


class Webhook(BaseHTTPRequestHandler):
    def do_POST(self):
        ip = ipaddress.ip_address(self.client_address[0])
        if ip.version == 6 and ip.ipv4_mapped:
            ip = ip.ipv4_mapped
        if not any(ip in rede for rede in REDES_PERMITIDAS):
            self.send_response(403)
            self.end_headers()
            return
        tamanho = int(self.headers.get("Content-Length") or 0)
        if tamanho > 20_000_000:
            self.send_response(413)
            self.end_headers()
            return
        corpo = self.rfile.read(tamanho)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")
        try:
            tratar_evento(json.loads(corpo or b"{}"))
        except Exception as e:  # um evento estranho nao pode derrubar o servico
            log(f"Evento ignorado: {e}")

    def log_message(self, *args):
        pass


def consultar_conexao():
    req = urllib.request.Request(f"{EVO_URL}/instance/connectionState/{INSTANCIA}", headers={"apikey": CHAVE})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            d = json.load(r)
        st = (d.get("instance") or {}).get("state") or d.get("state") or "desconhecido"
        erro = None
    except urllib.error.HTTPError as e:
        st, erro = "erro", f"HTTP {e.code}"
    except Exception as e:
        st, erro = "fora", str(e)
    with trava:
        mudou = st != estado["estado"]
        estado["estado"] = st
        estado["erro"] = erro
    if mudou:
        log(f"Conexao do WhatsApp: {st}" + (f" ({erro})" if erro else ""))
    gravar()


def laco_consulta():
    while True:
        try:
            consultar_conexao()
        except Exception as e:
            log(f"Erro ao consultar: {e}")
        time.sleep(INTERVALO)


def main():
    if not CHAVE:
        log("AVISO: API_KEY vazia. Confira o EnvironmentFile do servico.")
    os.makedirs(os.path.dirname(SAIDA), exist_ok=True)
    try:
        with open(SAIDA, encoding="utf-8") as f:
            estado["mensagens"] = json.load(f).get("mensagens", [])[-MAX_MENSAGENS:]
    except (OSError, ValueError):
        pass
    threading.Thread(target=laco_consulta, daemon=True).start()
    log(f"Recebendo webhooks na porta {PORTA}, gravando em {SAIDA}")
    ThreadingHTTPServer(("0.0.0.0", PORTA), Webhook).serve_forever()


if __name__ == "__main__":
    main()
