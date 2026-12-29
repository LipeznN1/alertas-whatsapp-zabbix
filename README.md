# Alertas de infraestrutura no WhatsApp

Envio de alertas do Zabbix e do sensor de temperatura do data center para grupos de WhatsApp, por meio da [Evolution API](https://github.com/EvolutionAPI/evolution-api). Inclui um aplicativo para Windows que exibe os mesmos alertas na área de trabalho.

## Componentes

| Diretório | Descrição |
|---|---|
| `evolution-api/` | Docker Compose da Evolution API com PostgreSQL e o serviço `evo-painel` |
| `zabbix/` | Tipo de mídia (webhook) para importação no Zabbix |
| `temperatura/` | Leitura do sensor HIT e envio dos alertas de temperatura, alagamento e gás |
| `alerta-infra/` | Aplicativo de notificação para Windows |
| `checar-alertas.sh` | Diagnóstico do ambiente |

Portas usadas no servidor:

| Porta | Serviço |
|---|---|
| 8090 | Evolution API |
| 8091 | Status em JSON, consultado pelo Alerta Infra |
| 8092 | Webhook da Evolution, restrito ao próprio servidor e à rede do Docker |

## Requisitos

- Servidor Ubuntu com Docker, Docker Compose e Python 3
- Zabbix 6.0 ou superior
- Número de WhatsApp dedicado aos alertas
- Acesso SSH ao Raspberry Pi do sensor HIT

## Instalação

Execute os comandos a partir da raiz do repositório, no servidor da Evolution.

### 1. Evolution API

```bash
sudo mkdir -p /opt/evolution
sudo cp evolution-api/docker-compose.yml /opt/evolution/
sudo cp evolution-api/.env.example /opt/evolution/.env
sudo chmod 600 /opt/evolution/.env
sudo nano /opt/evolution/.env
sudo docker compose --project-directory /opt/evolution up -d
```

Gere a chave da API e a senha do banco com `openssl rand -hex 32`.

Acesse `http://IP_DO_SERVIDOR:8090/manager`, crie uma instância e leia o QR Code com o número dos alertas. O nome da instância diferencia maiúsculas de minúsculas. Os exemplos usam `Zabbix`; para outro nome, ajuste também `EVO_INSTANCIA` em `evo-painel.service`.

Para consultar o ID dos grupos:

```bash
curl -s -H "apikey: CHAVE" "http://localhost:8090/group/fetchAllGroups/Zabbix?getParticipants=false"
```

### 2. Zabbix

1. Importe `zabbix/zabbix_mediatype_whatsapp.yaml` em **Alertas > Tipos de mídia**.
2. Ajuste os parâmetros `url` e `api_key` do tipo de mídia.
3. No usuário que recebe os alertas, adicione a mídia WhatsApp com o ID do grupo (`...@g.us`).
4. Crie um grupo de hosts com os equipamentos monitorados.
5. Crie uma ação de trigger com as condições abaixo e habilite a operação de recuperação:
   - grupo de hosts igual ao grupo criado;
   - nome do evento contém `Unavailable by ICMP ping`.

Os hosts precisam do template ICMP Ping.

### 3. Temperatura do data center

```bash
sudo apt install -y sshpass
sudo install -m 755 temperatura/temp-alerta.sh /usr/local/bin/temp-alerta.sh
sudo install -m 600 temperatura/temp-alerta.conf.example /etc/temp-alerta.conf
sudo nano /etc/temp-alerta.conf
```

O `sshpass` só é necessário para autenticação por senha. Valide a leitura e o envio antes de agendar:

```bash
sudo temp-alerta.sh --teste
sudo temp-alerta.sh --enviar-teste
sudo install -m 644 temperatura/temp-alerta.cron /etc/cron.d/temp-alerta
```

Principais parâmetros de `/etc/temp-alerta.conf`:

| Parâmetro | Padrão | Função |
|---|---|---|
| `TEMPERATURA_ALERTA` | 24.0 | Temperatura que dispara o alerta (°C) |
| `TEMPO_ALARME` | 90 | Tempo mínimo no limite antes do primeiro alerta (segundos) |
| `PASSO_AUMENTO` | 0.1 | Elevação que gera um novo alerta (°C) |
| `HISTERESE` | 0.5 | Queda abaixo do limite para considerar normalizado (°C) |
| `LEMBRETE_MIN` | 30 | Intervalo de repetição enquanto a temperatura segue alta (minutos) |
| `FALHAS_PARA_ALERTA` | 3 | Leituras consecutivas com falha antes de alertar |

Se o envio falhar, o script tenta novamente na execução seguinte.

### 4. Alerta Infra

No servidor, instale os serviços que publicam o status:

```bash
sudo install -m 644 evolution-api/evo-painel.py /usr/local/bin/evo-painel.py
sudo install -m 644 temperatura/temp-alerta-web.service evolution-api/evo-painel.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now temp-alerta-web evo-painel
```

Em cada computador:

1. Execute `alerta-infra\compilar.bat`, que usa o compilador C# do .NET Framework.
2. No `config.ini`, substitua `IP_DO_ZABBIX` e `IP_DO_SERVIDOR` e informe o token de um usuário somente leitura do Zabbix.
3. Execute `instalar.bat`. Não requer privilégios de administrador.

O aplicativo respeita as dependências entre triggers, ignora hosts em manutenção e avisa quando o WhatsApp é desconectado.

## Diagnóstico

```bash
sudo bash checar-alertas.sh
journalctl -t temp-alerta -n 20
```

O `checar-alertas.sh` verifica a Evolution, a conexão do WhatsApp, os grupos, a leitura do sensor e, opcionalmente, os envios do Zabbix. Ele não altera configurações nem envia mensagens.

| Sintoma | Causa provável |
|---|---|
| `No media defined for user` no Zabbix | Mídia WhatsApp não cadastrada no usuário |
| HTTP 404 no envio | Nome da instância incorreto na URL |
| HTTP 401 no envio | Chave da API incorreta |
| Alertas deixaram de chegar | WhatsApp desconectado; leia o QR Code novamente no `/manager` |

## Segurança

- Os arquivos `.env` e `temp-alerta.conf` contêm credenciais e não são versionados.
- Portas publicadas pelo Docker não passam pelo `ufw`. Para restringir o acesso à porta 8090, use a chain `DOCKER-USER` do iptables.
- A sessão do WhatsApp expira se o celular ficar 14 dias sem conexão.
