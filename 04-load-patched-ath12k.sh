#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0 [--boot]" >&2
  exit 1
fi

BOOT_MODE=0
if [[ "${1:-}" == "--boot" ]]; then
  BOOT_MODE=1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/ath12k-build"
ATH12K_KO="${BUILD_DIR}/ath12k.ko"
WIFI7_KO="${BUILD_DIR}/wifi7/ath12k_wifi7.ko"
DMESG_BEFORE="$(dmesg --time-format=iso | wc -l || echo 0)"

TAINT_CUR_A="$(cat /sys/module/ath12k/taint 2>/dev/null || true)"
TAINT_CUR_W="$(cat /sys/module/ath12k_wifi7/taint 2>/dev/null || true)"
if [[ "${TAINT_CUR_A}" == *O* && "${TAINT_CUR_W}" == *O* ]]; then
  echo "Gepatchte ath12k-Module bereits aktiv (taint: ath12k='${TAINT_CUR_A}', ath12k_wifi7='${TAINT_CUR_W}')."
  exit 0
fi

UNAME_R="$(uname -r)"
VM_A=""
VM_W=""
if [[ -f "${ATH12K_KO}" && -f "${WIFI7_KO}" ]]; then
  VM_A="$(modinfo -F vermagic "${ATH12K_KO}" 2>/dev/null || true)"
  VM_W="$(modinfo -F vermagic "${WIFI7_KO}" 2>/dev/null || true)"
fi

if [[ "${VM_A}" != "${UNAME_R} "* || "${VM_W}" != "${UNAME_R} "* ]]; then
  KBUILD_DIR="/lib/modules/${UNAME_R}/build"
  if [[ -d "${KBUILD_DIR}" ]] && command -v make >/dev/null 2>&1; then
    echo "==> Kernel ${UNAME_R} erkannt (Module sind für '${VM_A:-keine}') — baue ath12k automatisch neu..."
    if ! make -C "${KBUILD_DIR}" M="${BUILD_DIR}" clean || \
       ! make -C "${KBUILD_DIR}" M="${BUILD_DIR}" -j"$(nproc)" modules; then
      echo "Warnung: Automatischer Build für Kernel ${UNAME_R} fehlgeschlagen — Stock-Treiber bleibt aktiv." >&2
      if [[ ${BOOT_MODE} -eq 1 ]]; then
        exit 0
      fi
      exit 1
    fi
    chown -R --reference="${SCRIPT_DIR}" "${BUILD_DIR}" >/dev/null 2>&1 || true
    VM_A="$(modinfo -F vermagic "${ATH12K_KO}" 2>/dev/null || true)"
    VM_W="$(modinfo -F vermagic "${WIFI7_KO}" 2>/dev/null || true)"
  fi

  if [[ "${VM_A}" != "${UNAME_R} "* || "${VM_W}" != "${UNAME_R} "* ]]; then
    echo "Kernel ${UNAME_R} passt nicht zu gebauten Modulen (${VM_A:-keine}) — kernel-devel-${UNAME_R} installiert? Stock-Treiber bleibt aktiv." >&2
    if [[ ${BOOT_MODE} -eq 1 ]]; then
      exit 0
    fi
    exit 1
  fi
fi

echo "==> [1/4] Stoppe owlyd (falls aktiv)..."
systemctl stop owlyd.service >/dev/null 2>&1 || true

echo "==> [2/4] Entlade Stock-ath12k-Module (sequenziell via rmmod)..."
if [[ -d /sys/module/ath12k_wifi7 ]]; then
  rmmod ath12k_wifi7 || {
    echo "Fehler beim Entladen von ath12k_wifi7, stelle Stock-Treiber wieder her..." >&2
    modprobe ath12k_wifi7 || true
    exit 1
  }
  sleep 0.5
fi
if [[ -d /sys/module/ath12k ]]; then
  rmmod ath12k || {
    echo "Fehler beim Entladen von ath12k, stelle Stock-Treiber wieder her..." >&2
    modprobe ath12k_wifi7 || true
    exit 1
  }
  sleep 0.5
fi

echo "==> [3/4] Stage SELinux-Kontext & lade gepatchte Module in den RAM..."
STAGE_DIR="/usr/local/lib/ath12k-airdrop/${UNAME_R}"
install -d -m 0755 "${STAGE_DIR}"
install -m 0644 "${ATH12K_KO}" "${STAGE_DIR}/ath12k.ko"
install -m 0644 "${WIFI7_KO}" "${STAGE_DIR}/ath12k_wifi7.ko"
chcon -t modules_object_t "${STAGE_DIR}" "${STAGE_DIR}/ath12k.ko" "${STAGE_DIR}/ath12k_wifi7.ko" >/dev/null 2>&1 || true

modprobe mac80211 cfg80211 mhi qmi_helpers

rollback_to_stock() {
  echo "Fehler beim Laden der gepatchten Module — stelle Stock-Treiber wieder her..." >&2
  rmmod ath12k_wifi7 >/dev/null 2>&1 || true
  rmmod ath12k >/dev/null 2>&1 || true
  modprobe ath12k_wifi7 || true
  if [[ ${BOOT_MODE} -eq 1 ]]; then
    exit 0
  fi
  exit 1
}

if ! insmod "${STAGE_DIR}/ath12k.ko"; then
  rollback_to_stock
fi
if ! insmod "${STAGE_DIR}/ath12k_wifi7.ko"; then
  rollback_to_stock
fi

TAINT_A="$(cat /sys/module/ath12k/taint 2>/dev/null || true)"
TAINT_W="$(cat /sys/module/ath12k_wifi7/taint 2>/dev/null || true)"
if [[ "${TAINT_A}" != *O* || "${TAINT_W}" != *O* ]]; then
  echo "Fehler: Gepatchte Out-of-Tree-Module nicht aktiv (taint ath12k='${TAINT_A}', ath12k_wifi7='${TAINT_W}')." >&2
  rollback_to_stock
fi
echo "    Verifiziert: Gepatchte Module aktiv (taint: ath12k='${TAINT_A}', ath12k_wifi7='${TAINT_W}')."

echo "==> [4/4] Warte auf WLAN-Interface wlp195s0 (max. 15s)..."
FOUND=0
for _ in $(seq 1 30); do
  if ip link show wlp195s0 >/dev/null 2>&1; then
    FOUND=1
    break
  fi
  sleep 0.5
done

if [[ ${FOUND} -eq 1 ]]; then
  echo "    wlp195s0 ist wieder da."
  if command -v nmcli >/dev/null 2>&1; then
    nmcli device set wlp195s0 managed yes >/dev/null 2>&1 || true
  fi
else
  echo "    Warnung: wlp195s0 nach 15s noch nicht sichtbar (evtl. anderer Name in 'ip link')."
fi

echo "==> Neue Kernel-Meldungen (ath12k):"
dmesg --time-format=iso | tail -n +"$((DMESG_BEFORE + 1))" | grep -iE "ath12k|wlp" || true
echo "==> Fertig! Hinweis: Die Module sind nur im RAM geladen (Reboot stellt Stock wieder her)."
