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
echo "==> Basis-Interface: ${IFACE} (MAC: ${STA_MAC})"
echo "==> Tipp: Öffne auf dem iPhone/Mac jetzt AirDrop / Teilen-Menü ('Für jeden 10 Minuten')!"

if ip link show "${MON}" >/dev/null 2>&1; then
  iw dev "${MON}" del
fi

echo "==> Erstelle temporäres Monitor-Interface ${MON}..."
iw dev "${IFACE}" interface add "${MON}" type monitor
ip link set "${MON}" address "${STA_MAC}" || echo "    Hinweis: MAC auf ${MON} konnte nicht gesetzt werden (nicht kritisch für RX)."
ip link set "${MON}" up

echo "==> Lausche 8 Sekunden auf ${MON} (max. 50 Frames, WLAN bleibt verbunden)..."
set +e
timeout 8 tcpdump -i "${MON}" -e -n -c 50 > "${TMP_LOG}" 2>&1
TCPDUMP_RC=$?
set -e

echo "==> tcpdump Ergebnis (Exit-Code ${TCPDUMP_RC}):"
cat "${TMP_LOG}"

echo "==> Suche nach Apple AWDL Action-Frames (OUI 00:17:f2)..."
if grep -qiE "00:17:f2|awdl|Action" "${TMP_LOG}"; then
  echo "    Treffer gefunden:"
  grep -iE "00:17:f2|awdl|Action" "${TMP_LOG}" | head -n 10
else
  echo "    Keine expliziten AWDL-Treffer im 8s-Ausschnitt (evtl. anderer Kanal als der AP-Kanal)."
fi

echo "==> Neue Kernel-Meldungen (ath12k / ${MON}):"
dmesg --time-format=iso | tail -n +"$((DMESG_BEFORE + 1))" | grep -iE "ath12k|${MON}|monitor" || echo "    (keine)"
