#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RPM_PATH="${SCRIPT_DIR}/owly-0.5.0-1.x86_64.rpm"
RADIO_CONF="${SCRIPT_DIR}/config/radio.toml"
DRIVERS_CONF="${SCRIPT_DIR}/config/drivers.toml"

if [[ ! -f "${RPM_PATH}" ]]; then
  echo "Fehler: ${RPM_PATH} nicht gefunden." >&2
  exit 1
fi

echo "==> [1/5] Installiere owly RPM und hostapd..."
dnf install -y "${RPM_PATH}" hostapd

echo "==> [2/5] Installiere Konfiguration nach /etc/owly/..."
install -d -m 0755 /etc/owly
install -m 0644 "${RADIO_CONF}" /etc/owly/radio.toml
install -m 0644 "${DRIVERS_CONF}" /etc/owly/drivers.toml

echo "==> [3/5] Prüfe firewalld für AirDrop-Port (TCP 8771)..."
if systemctl is-active --quiet firewalld; then
  DEFAULT_ZONE="$(firewall-cmd --get-default-zone)"
  PORTS="$(firewall-cmd --zone="${DEFAULT_ZONE}" --list-ports || true)"
  if echo " ${PORTS} " | grep -qE " (8771/tcp|1025-65535/tcp) "; then
    echo "    TCP 8771 ist in Zone '${DEFAULT_ZONE}' bereits erlaubt (${PORTS})."
  else
    echo "    Öffne TCP 8771 in Zone '${DEFAULT_ZONE}'..."
    firewall-cmd --zone="${DEFAULT_ZONE}" --add-port=8771/tcp --permanent
    firewall-cmd --reload
  fi
else
  echo "    firewalld ist nicht aktiv, übersprungen."
fi

echo "==> [4/5] Lade systemd und NetworkManager-Konfiguration neu..."
systemctl daemon-reload
if systemctl is-active --quiet NetworkManager; then
  nmcli general reload conf
fi

echo "==> [5/5] Starte owly doctor..."
owly doctor || true
