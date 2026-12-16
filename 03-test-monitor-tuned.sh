#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0" >&2
  exit 1
fi

IFACE="${1:-wlp195s0}"
MON="owlymon0"
TMP_LOG="$(mktemp)"
DMESG_BEFORE="$(dmesg --time-format=iso | wc -l || echo 0)"

cleanup() {
  if ip link show "${MON}" >/dev/null 2>&1; then
    ip link set "${MON}" down >/dev/null 2>&1 || true
    iw dev "${MON}" del >/dev/null 2>&1 || true
  fi
  rm -f "${TMP_LOG}"
}
trap cleanup EXIT

if ! ip link show "${IFACE}" >/dev/null 2>&1; then
  echo "Fehler: Interface ${IFACE} nicht gefunden." >&2
  exit 1
fi

STA_MAC="$(cat "/sys/class/net/${IFACE}/address")"
CHAN_LINE="$(iw dev "${IFACE}" info | grep -E '^\s*channel ' || true)"
if [[ -z "${CHAN_LINE}" ]]; then
  echo "Fehler: Konnte aktuellen Kanal von ${IFACE} nicht ermitteln (WLAN verbunden?)." >&2
  exit 1
fi

read -r FREQ WIDTH CENTER1 <<<"$(python3 -c '
import re, sys
line = sys.argv[1]
m_freq = re.search(r"\((\d+)\s*MHz\)", line)
m_width = re.search(r"width:\s*(\d+)\s*MHz", line)
m_c1 = re.search(r"center1:\s*(\d+)\s*MHz", line)
no_ht = "no HT" in line
freq = m_freq.group(1) if m_freq else ""
width = m_width.group(1) if m_width else "20"
c1 = m_c1.group(1) if m_c1 else ""
if width == "20":
    width_arg = "NOHT" if no_ht else "HT20"
    c1 = ""
else:
    width_arg = width
print(freq, width_arg, c1)
' "${CHAN_LINE}")"

if [[ -z "${FREQ}" ]]; then
  echo "Fehler: Konnte Frequenz aus '${CHAN_LINE}' nicht parsen." >&2
  exit 1
fi

echo "==> Basis-Interface: ${IFACE} (MAC: ${STA_MAC})"
echo "==> Aktuelle Kanalinfo: ${CHAN_LINE#*$'\t'}"

if ip link show "${MON}" >/dev/null 2>&1; then
  iw dev "${MON}" del
fi

echo "==> Erstelle Monitor-Interface ${MON}..."
iw dev "${IFACE}" interface add "${MON}" type monitor
ip link set "${MON}" address "${STA_MAC}" || echo "    Hinweis: MAC auf ${MON} konnte nicht gesetzt werden."
ip link set "${MON}" up

if [[ -n "${CENTER1}" ]]; then
  SET_FREQ_CMD=(iw dev "${MON}" set freq "${FREQ}" "${WIDTH}" "${CENTER1}")
else
  SET_FREQ_CMD=(iw dev "${MON}" set freq "${FREQ}" "${WIDTH}")
fi

echo "==> Tune ${MON}: ${SET_FREQ_CMD[*]}"
set +e
"${SET_FREQ_CMD[@]}"
SET_FREQ_RC=$?
set -e
echo "    set freq Exit-Code: ${SET_FREQ_RC}"

echo "==> Lausche 6 Sekunden auf ${MON} (Filter: not wlan addr2 ${STA_MAC}, max. 25 echte RX-Frames)..."
set +e
timeout 6 tcpdump -i "${MON}" -e -n -c 25 "not wlan addr2 ${STA_MAC}" > "${TMP_LOG}" 2>&1
TCPDUMP_RC=$?
set -e

echo "==> tcpdump Ergebnis (Exit-Code ${TCPDUMP_RC}):"
cat "${TMP_LOG}"

echo "==> Neue Kernel-Meldungen (ath12k / ${MON} / monitor / vdev):"
dmesg --time-format=iso | tail -n +"$((DMESG_BEFORE + 1))" | grep -iE "ath12k|${MON}|monitor|vdev" || echo "    (keine)"
