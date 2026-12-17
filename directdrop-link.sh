#!/usr/bin/env bash
set -euo pipefail

RUN_DIR="/run/directdrop"
CTRL_DIR="${RUN_DIR}/ctrl"
WPA_CONF="${RUN_DIR}/wpa.conf"
WPA_PID="${RUN_DIR}/wpa.pid"
WPA_LOG="${RUN_DIR}/wpa.log"
IFACE="ddrop0"

require_root() {
  if [[ ${EUID} -ne 0 ]]; then
    echo "Bitte mit sudo/pkexec ausführen: sudo $0 $*" >&2
    exit 1
  fi
}

detect_wifi() {
  local cur_phy="" cur_if="" cur_type=""
  WIFI_IFACE=""
  WIFI_PHY=""
  while IFS= read -r line; do
    if [[ "${line}" =~ ^phy#([0-9]+) ]]; then
      cur_phy="phy${BASH_REMATCH[1]}"
    elif [[ "${line}" =~ ^[[:space:]]*Interface[[:space:]]+([^[:space:]]+) ]]; then
      cur_if="${BASH_REMATCH[1]}"
      cur_type=""
    elif [[ "${line}" =~ ^[[:space:]]*type[[:space:]]+([^[:space:]]+) ]]; then
      cur_type="${BASH_REMATCH[1]}"
      if [[ "${cur_type}" == "managed" && "${cur_if}" != "${IFACE}" ]]; then
        WIFI_IFACE="${cur_if}"
        WIFI_PHY="${cur_phy}"
        return 0
      fi
    fi
  done < <(iw dev)
  echo "Fehler: Kein aktives managed WLAN-Interface gefunden." >&2
  exit 1
}

check_owly_conflict() {
  if [[ -d /sys/class/net/owlygo0 || -d /sys/class/net/owlymon0 || -d /sys/class/net/owlyibss0 ]]; then
    echo "Fehler: AirDrop (owly) ist noch aktiv. Bitte zuerst AirDrop stoppen, bevor DirectDrop gestartet wird." >&2
    exit 1
  fi
}

stop_wpa() {
  if [[ -f "${WPA_PID}" ]]; then
    local pid
    pid="$(cat "${WPA_PID}" 2>/dev/null || true)"
    if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
      kill "${pid}" 2>/dev/null || true
      for _ in $(seq 1 16); do
        if ! kill -0 "${pid}" 2>/dev/null; then
          break
        fi
        sleep 0.15
      done
      if kill -0 "${pid}" 2>/dev/null; then
        kill -9 "${pid}" 2>/dev/null || true
      fi
    fi
  fi
  rm -f "${WPA_PID}"
}

cleanup_ddrop() {
  stop_wpa
  if [[ -d "/sys/class/net/${IFACE}" ]]; then
    ip link set "${IFACE}" down >/dev/null 2>&1 || true
    iw dev "${IFACE}" del >/dev/null 2>&1 || true
  fi
  rm -rf "${RUN_DIR}"
}

wait_wpa_completed() {
  local max_ticks="$1"
  local i state
  for i in $(seq 1 "${max_ticks}"); do
    if [[ -f "${WPA_PID}" ]]; then
      local pid
      pid="$(cat "${WPA_PID}" 2>/dev/null || true)"
      if [[ -n "${pid}" ]] && ! kill -0 "${pid}" 2>/dev/null; then
        return 1
      fi
    fi
    state="$(wpa_cli -p "${CTRL_DIR}" -i "${IFACE}" status 2>/dev/null | awk -F= '$1=="wpa_state"{print $2}' || true)"
    if [[ "${state}" == "COMPLETED" ]]; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

write_host_conf() {
  local ssid="$1" psk="$2" freq="$3" ht40="$4" vht="$5" chwidth="$6" cf1="$7"
  install -d -m 0755 "${RUN_DIR}" "${CTRL_DIR}"
  {
    echo "ctrl_interface=${CTRL_DIR}"
    echo "p2p_disabled=1"
    echo "country=DE"
    echo "ap_scan=2"
    echo "network={"
    printf '    ssid="%s"\n' "${ssid}"
    echo "    mode=3"
    echo "    proto=RSN"
    echo "    key_mgmt=WPA-PSK"
    echo "    pairwise=CCMP"
    echo "    group=CCMP"
    printf '    psk="%s"\n' "${psk}"
    echo "    frequency=${freq}"
    echo "    ht40=${ht40}"
    echo "    vht=${vht}"
    if [[ "${vht}" == "1" ]]; then
      echo "    max_oper_chwidth=${chwidth}"
      echo "    vht_center_freq1=${cf1}"
    fi
    echo "}"
  } > "${WPA_CONF}"
  chmod 0600 "${WPA_CONF}"
}

cmd_host() {
  require_root "$@"
  local ssid="${1:-}"
  local psk="${2:-}"
  if [[ -z "${ssid}" || ${#ssid} -gt 32 ]]; then
    echo "Fehler: SSID muss 1–32 Zeichen lang sein." >&2
    exit 2
  fi
  if [[ ${#psk} -lt 8 || ${#psk} -gt 63 ]]; then
    echo "Fehler: Passwort/Code muss 8–63 Zeichen lang sein." >&2
    exit 2
  fi

  check_owly_conflict
  cleanup_ddrop
  detect_wifi

  echo "==> Erstelle P2P-GO Interface ${IFACE} auf ${WIFI_PHY} (neben ${WIFI_IFACE})..."
  iw phy "${WIFI_PHY}" interface add "${IFACE}" type __p2pgo
  if command -v nmcli >/dev/null 2>&1; then
    nmcli device set "${IFACE}" managed no >/dev/null 2>&1 || true
  fi
  ip link set "${IFACE}" up

  local profiles=(
    "5 GHz Ch 149 (VHT80)|5745|1|1|1|5775"
    "5 GHz Ch 149 (HT40)|5745|1|0|0|0"
    "5 GHz Ch 149 (HT20)|5745|0|0|0|0"
    "2.4 GHz Ch 6 (HT20)|2437|0|0|0|0"
  )

  local entry label freq ht40 vht chwidth cf1 started=0 active_label=""
  for entry in "${profiles[@]}"; do
    IFS='|' read -r label freq ht40 vht chwidth cf1 <<< "${entry}"
    echo "==> Starte DirectDrop-Host (${label})..."
    stop_wpa
    rm -f "${WPA_LOG}"
    write_host_conf "${ssid}" "${psk}" "${freq}" "${ht40}" "${vht}" "${chwidth}" "${cf1}"
    if wpa_supplicant -B -P "${WPA_PID}" -D nl80211 -i "${IFACE}" -c "${WPA_CONF}" -f "${WPA_LOG}" >/dev/null 2>&1; then
      if wait_wpa_completed 16; then
        started=1
        active_label="${label}"
        break
      fi
    fi
    echo "    ${label} fehlgeschlagen, versuche Fallback..."
  done

  if [[ ${started} -ne 1 ]]; then
    echo "Fehler: DirectDrop-Host konnte auf keinem Kanal gestartet werden." >&2
    tail -n 25 "${WPA_LOG}" 2>/dev/null >&2 || true
    cleanup_ddrop
    exit 1
  fi

  ip addr replace 10.213.42.1/24 dev "${IFACE}"
  ip link set "${IFACE}" up
  printf '%s\n' "host" > "${RUN_DIR}/role"
  printf '%s\n' "${active_label}" > "${RUN_DIR}/mode"
  printf '%s\n' "${ssid}" > "${RUN_DIR}/ssid"
  echo "==> DirectDrop-Host aktiv: ${active_label}, SSID='${ssid}', IP=10.213.42.1"
}

cmd_join() {
  require_root "$@"
  local ssid="${1:-}"
  local psk="${2:-}"
  if [[ -z "${ssid}" || ${#ssid} -gt 32 ]]; then
    echo "Fehler: SSID muss 1–32 Zeichen lang sein." >&2
    exit 2
  fi
  if [[ ${#psk} -lt 8 || ${#psk} -gt 63 ]]; then
    echo "Fehler: Passwort/Code muss 8–63 Zeichen lang sein." >&2
    exit 2
  fi

  check_owly_conflict
  cleanup_ddrop
  detect_wifi

  echo "==> Erstelle P2P-Client Interface ${IFACE} auf ${WIFI_PHY} (neben ${WIFI_IFACE})..."
  iw phy "${WIFI_PHY}" interface add "${IFACE}" type __p2pcl
  if command -v nmcli >/dev/null 2>&1; then
    nmcli device set "${IFACE}" managed no >/dev/null 2>&1 || true
  fi
  ip link set "${IFACE}" up

  install -d -m 0755 "${RUN_DIR}" "${CTRL_DIR}"
  {
    echo "ctrl_interface=${CTRL_DIR}"
    echo "p2p_disabled=1"
    echo "country=DE"
    echo "ap_scan=1"
    echo "freq_list=5745 5220 2437"
    echo "network={"
    printf '    ssid="%s"\n' "${ssid}"
    echo "    proto=RSN"
    echo "    key_mgmt=WPA-PSK"
    echo "    pairwise=CCMP"
    echo "    group=CCMP"
    printf '    psk="%s"\n' "${psk}"
    echo "    scan_freq=5745 5220 2437"
    echo "}"
  } > "${WPA_CONF}"
  chmod 0600 "${WPA_CONF}"

  echo "==> Verbinde mit '${ssid}'..."
  if ! wpa_supplicant -B -P "${WPA_PID}" -D nl80211 -i "${IFACE}" -c "${WPA_CONF}" -f "${WPA_LOG}" >/dev/null 2>&1; then
    echo "Fehler: wpa_supplicant konnte nicht gestartet werden." >&2
    cleanup_ddrop
    exit 1
  fi

  if ! wait_wpa_completed 60; then
    echo "Fehler: Verbindung zu '${ssid}' nach 15 s fehlgeschlagen (Host aktiv und Code identisch?)." >&2
    tail -n 25 "${WPA_LOG}" 2>/dev/null >&2 || true
    cleanup_ddrop
    exit 1
  fi

  ip addr replace 10.213.42.2/24 dev "${IFACE}"
  ip link set "${IFACE}" up
  printf '%s\n' "client" > "${RUN_DIR}/role"
  printf '%s\n' "P2P-Client" > "${RUN_DIR}/mode"
  printf '%s\n' "${ssid}" > "${RUN_DIR}/ssid"
  echo "==> Verbunden mit '${ssid}', IP=10.213.42.2"
}

cmd_stop() {
  require_root "$@"
  cleanup_ddrop
  echo "==> DirectDrop-Link beendet."
}

cmd_status() {
  python3 - <<'PY'
import json, re, subprocess
from pathlib import Path

run_dir = Path("/run/directdrop")
net_dir = Path("/sys/class/net/ddrop0")
active = net_dir.exists()

def read_txt(p: Path) -> str:
    try:
        return p.read_text(encoding="utf-8").strip()
    except OSError:
        return ""

info = {
    "active": active,
    "iface": "ddrop0" if active else "",
    "role": read_txt(run_dir / "role") if active else "",
    "mode": read_txt(run_dir / "mode") if active else "",
    "ssid": read_txt(run_dir / "ssid") if active else "",
    "ip": "",
    "freq": None,
    "channel": None,
    "width": "",
    "bitrate": "",
    "connected_stations": 0,
}

if active:
    p_ip = subprocess.run(["ip", "-4", "-o", "addr", "show", "ddrop0"], capture_output=True, text=True)
    m = re.search(r"inet\s+([0-9.]+)", p_ip.stdout)
    if m:
        info["ip"] = m.group(1)

    p_iw = subprocess.run(["iw", "dev", "ddrop0", "info"], capture_output=True, text=True)
    mf = re.search(r"channel\s+(\d+)\s+\((\d+)\s+MHz\),\s*width:\s*([^,\n]+)", p_iw.stdout)
    if mf:
        info["channel"] = int(mf.group(1))
        info["freq"] = int(mf.group(2))
        info["width"] = mf.group(3).strip()

    p_sta = subprocess.run(["iw", "dev", "ddrop0", "station", "dump"], capture_output=True, text=True)
    info["connected_stations"] = len(re.findall(r"^Station\s+", p_sta.stdout, flags=re.M))
    mr = re.search(r"tx bitrate:\s*(.+)", p_sta.stdout)
    if mr:
        info["bitrate"] = mr.group(1).strip()

print(json.dumps(info))
PY
}

SUBCMD="${1:-}"
shift || true
case "${SUBCMD}" in
  host)
    cmd_host "$@"
    ;;
  join)
    cmd_join "$@"
    ;;
  stop)
    cmd_stop "$@"
    ;;
  status)
    cmd_status "$@"
    ;;
  *)
    echo "Verwendung: $0 <host <SSID> <PSK> | join <SSID> <PSK> | stop | status>" >&2
    exit 2
    ;;
esac
