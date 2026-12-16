#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0 <concurrent|exclusive|shared>" >&2
  exit 1
fi

MODE="${1:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${MODE}" in
  concurrent)
    SRC="${SCRIPT_DIR}/config/drivers-concurrent.toml"
    ;;
  exclusive)
    SRC="${SCRIPT_DIR}/config/drivers.toml"
    ;;
  shared)
    SRC="${SCRIPT_DIR}/config/drivers-shared.toml"
    ;;
  *)
    echo "Verwendung: sudo $0 <concurrent|exclusive|shared>" >&2
    exit 2
    ;;
esac

systemctl stop owlyd.service >/dev/null 2>&1 || true
install -d -m 0755 /etc/owly
if [[ -f "${SCRIPT_DIR}/config/radio.toml" ]]; then
  install -m 0644 "${SCRIPT_DIR}/config/radio.toml" /etc/owly/radio.toml
fi
install -m 0644 "${SRC}" /etc/owly/drivers.toml
echo "==> Modus '${MODE}' nach /etc/owly/drivers.toml kopiert."
echo "==> owly doctor:"
owly doctor || true
