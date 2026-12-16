#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0" >&2
  exit 1
fi

UNIT_PATH="/etc/systemd/system/ath12k-airdrop.service"
WRAPPER="/usr/local/sbin/ath12k-airdrop-load"
STAGE_ROOT="/usr/local/lib/ath12k-airdrop"

echo "==> Deaktiviere Autostart-Service (ath12k-airdrop.service)..."
systemctl disable ath12k-airdrop.service >/dev/null 2>&1 || true
rm -f "${UNIT_PATH}" "${WRAPPER}"
rm -rf "${STAGE_ROOT}"
systemctl daemon-reload

echo "==> Autostart entfernt. Beim nächsten Neustart lädt wieder der Stock-Treiber."
