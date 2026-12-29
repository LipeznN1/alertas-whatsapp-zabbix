# Infrastructure alerts on WhatsApp

Sends Zabbix alerts and data center temperature sensor alerts to WhatsApp groups through the [Evolution API](https://github.com/EvolutionAPI/evolution-api).

## Components

| Path | Description |
|---|---|
| `evolution-api/` | Docker Compose for the Evolution API with PostgreSQL |
| `zabbix/` | Media type (webhook) to import into Zabbix |
| `temperature/` | HIT sensor reading and temperature, flood and gas alerts |
| `check-alerts.sh` | Environment diagnostics |

The Evolution API responds on port 8090 of the server.

## Requirements

- Ubuntu server with Docker, Docker Compose and Python 3
- Zabbix 6.0 or later
- WhatsApp number dedicated to the alerts
- SSH access to the Raspberry Pi of the HIT sensor

## Installation

Run the commands from the repository root, on the Evolution server.

### 1. Evolution API

```bash
sudo mkdir -p /opt/evolution
sudo cp evolution-api/docker-compose.yml /opt/evolution/
sudo cp evolution-api/.env.example /opt/evolution/.env
sudo chmod 600 /opt/evolution/.env
sudo nano /opt/evolution/.env
sudo docker compose --project-directory /opt/evolution up -d
```

Generate the API key and the database password with `openssl rand -hex 32`.

Open `http://SERVER_IP:8090/manager`, create an instance and scan the QR code with the alert number. The instance name is case-sensitive. The examples use `Zabbix`.

To look up the group IDs:

```bash
curl -s -H "apikey: API_KEY" "http://localhost:8090/group/fetchAllGroups/Zabbix?getParticipants=false"
```

### 2. Zabbix

1. Import `zabbix/zabbix_mediatype_whatsapp.yaml` under **Alerts > Media types**.
2. Set the `url` and `api_key` parameters of the media type.
3. For the user that receives the alerts, add the WhatsApp media with the group ID (`...@g.us`).
4. Create a host group with the monitored equipment.
5. Create a trigger action with the conditions below and enable the recovery operation:
   - host group equals the group created;
   - event name contains `Unavailable by ICMP ping`.

The hosts need the ICMP Ping template.

### 3. Data center temperature

```bash
sudo apt install -y sshpass
sudo install -m 755 temperature/temp-alert.sh /usr/local/bin/temp-alert.sh
sudo install -m 600 temperature/temp-alert.conf.example /etc/temp-alert.conf
sudo nano /etc/temp-alert.conf
```

`sshpass` is only needed for password authentication. Validate reading and sending before scheduling:

```bash
sudo temp-alert.sh --test
sudo temp-alert.sh --send-test
sudo install -m 644 temperature/temp-alert.cron /etc/cron.d/temp-alert
```

Main parameters of `/etc/temp-alert.conf`:

| Parameter | Default | Purpose |
|---|---|---|
| `ALERT_TEMPERATURE` | 24.0 | Temperature that triggers the alert (°C) |
| `ALARM_DELAY` | 90 | Minimum time at the limit before the first alert (seconds) |
| `RISE_STEP` | 0.1 | Increase that triggers a new alert (°C) |
| `HYSTERESIS` | 0.5 | Drop below the limit to be considered normal (°C) |
| `REMINDER_MIN` | 30 | Repeat interval while the temperature stays high (minutes) |
| `FAILURES_TO_ALERT` | 3 | Consecutive failed readings before alerting |

If sending fails, the script tries again on the next run.

## Diagnostics

```bash
sudo bash check-alerts.sh
journalctl -t temp-alert -n 20
```

`check-alerts.sh` checks Evolution, the WhatsApp connection, the groups, the sensor reading and, optionally, the messages sent by Zabbix. It does not change settings or send messages.

| Symptom | Likely cause |
|---|---|
| `No media defined for user` in Zabbix | WhatsApp media not added to the user |
| HTTP 404 when sending | Wrong instance name in the URL |
| HTTP 401 when sending | Wrong API key |
| Alerts stopped arriving | WhatsApp disconnected; scan the QR code again in `/manager` |

## Security

- The `.env` and `temp-alert.conf` files contain credentials and are not versioned.
- Ports published by Docker bypass `ufw`. To restrict access to port 8090, use the iptables `DOCKER-USER` chain.
- The WhatsApp session expires if the phone stays offline for 14 days.
