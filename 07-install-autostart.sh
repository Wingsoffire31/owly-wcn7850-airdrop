#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOADER="${SCRIPT_DIR}/04-load-patched-ath12k.sh"
WRAPPER="/usr/local/sbin/ath12k-airdrop-load"
UNIT_PATH="/etc/systemd/system/ath12k-airdrop.service"

if [[ ! -x "${LOADER}" ]]; then
  echo "Fehler: ${LOADER} nicht ausführbar gefunden." >&2
  exit 1
fi

echo "==> Erstelle SELinux-kompatiblen Wrapper ${WRAPPER}..."
install -d -m 0755 /usr/local/sbin
cat >"${WRAPPER}" <<EOF
#!/usr/bin/env bash
exec /usr/bin/bash "${LOADER}" "\$@"
EOF
chmod 0755 "${WRAPPER}"
restorecon "${WRAPPER}" >/dev/null 2>&1 || true

echo "==> Erstelle ${UNIT_PATH}..."
cat >"${UNIT_PATH}" <<EOF
[Unit]
Description=Load patched ath12k/ath12k_wifi7 modules for AirDrop (WCN7850)
After=systemd-udev-settle.service local-fs.target
Before=NetworkManager.service

[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=180
ExecStart=${WRAPPER} --boot

[Install]
WantedBy=multi-user.target
EOF
restorecon "${UNIT_PATH}" >/dev/null 2>&1 || true

echo "==> Aktiviere Autostart-Service (ath12k-airdrop.service)..."
systemctl daemon-reload
systemctl enable ath12k-airdrop.service

echo "==> Lade gepatchten Treiber jetzt in den RAM..."
"${WRAPPER}" --boot

echo "==> Fertig! Der gepatchte Treiber wird ab sofort bei jedem Boot (und nach Kernel-Updates) automatisch geladen."
