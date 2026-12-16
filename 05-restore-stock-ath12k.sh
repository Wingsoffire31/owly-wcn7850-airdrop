#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Bitte mit sudo ausführen: sudo $0 [--pci-reset]" >&2
  exit 1
fi

PCI_RESET=0
if [[ "${1:-}" == "--pci-reset" ]]; then
  PCI_RESET=1
fi

PCI_DEV="0000:c3:00.0"

echo "==> Stoppe owlyd (falls aktiv)..."
systemctl stop owlyd.service >/dev/null 2>&1 || true

echo "==> Entferne eventuelle Owly-Reste (owlymon0/owlyap0/owlygo0/owlyibss0)..."
for ifc in owlymon0 owlyap0 owlygo0 owlyibss0; do
  if ip link show "${ifc}" >/dev/null 2>&1; then
    ip link set "${ifc}" down >/dev/null 2>&1 || true
    iw dev "${ifc}" del >/dev/null 2>&1 || true
  fi
done

echo "==> Entlade gepatchte ath12k-Module..."
if [[ -d /sys/module/ath12k_wifi7 ]]; then
  rmmod ath12k_wifi7
  sleep 0.5
fi
if [[ -d /sys/module/ath12k ]]; then
  rmmod ath12k
  sleep 0.5
fi

if [[ ${PCI_RESET} -eq 1 ]]; then
  echo "==> Führe PCIe Cold-Reset für ${PCI_DEV} durch..."
  if [[ -e "/sys/bus/pci/devices/${PCI_DEV}/remove" ]]; then
    echo 1 > "/sys/bus/pci/devices/${PCI_DEV}/remove"
    sleep 1
    echo 1 > /sys/bus/pci/rescan
    sleep 1
  fi
fi

echo "==> Lade originale Fedora-Stock-Module..."
modprobe ath12k_wifi7

TAINT_A="$(cat /sys/module/ath12k/taint 2>/dev/null || true)"
if [[ -z "${TAINT_A}" ]]; then
  echo "    Verifiziert: Stock-Treiber aktiv (taint='')."
else
  echo "    Warnung: /sys/module/ath12k/taint='${TAINT_A}' (unerwartet)."
fi

FOUND=0
for _ in $(seq 1 30); do
  if ip link show wlp195s0 >/dev/null 2>&1; then
    FOUND=1
    break
  fi
  sleep 0.5
done

if [[ ${FOUND} -eq 0 && ${PCI_RESET} -eq 0 && -e "/sys/bus/pci/devices/${PCI_DEV}/remove" ]]; then
  echo "==> wlp195s0 nicht sichtbar – versuche automatischen PCIe-Rescan..."
  rmmod ath12k_wifi7 2>/dev/null || true
  rmmod ath12k 2>/dev/null || true
  echo 1 > "/sys/bus/pci/devices/${PCI_DEV}/remove"
  sleep 1
  echo 1 > /sys/bus/pci/rescan
  sleep 1
  modprobe ath12k_wifi7
  for _ in $(seq 1 30); do
    if ip link show wlp195s0 >/dev/null 2>&1; then
      FOUND=1
      break
    fi
    sleep 0.5
  done
fi

if [[ ${FOUND} -eq 1 ]]; then
  echo "==> Stelle NetworkManager-Verbindung auf wlp195s0 sicher..."
  if command -v nmcli >/dev/null 2>&1; then
    nmcli radio wifi on >/dev/null 2>&1 || true
    nmcli device set wlp195s0 managed yes >/dev/null 2>&1 || true
    nmcli device connect wlp195s0 >/dev/null 2>&1 || true
  fi
  echo "==> Stock-Treiber geladen, wlp195s0 ist wieder da."
  exit 0
fi

echo "Hinweis: Stock-Treiber geladen; warte ggf. kurz auf NetworkManager-Reconnect."
