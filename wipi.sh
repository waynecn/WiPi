#!/bin/bash

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Read a value from .env, tolerating spaces around '=' and quoted values
# (the documented .env format is python-dotenv style, which bash cannot source).
read_env_value() {
  local key="$1"
  local default_value="$2"
  local value=""

  if [ -f "$SCRIPT_DIR/.env" ]; then
    value="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$SCRIPT_DIR/.env" | tail -n 1)"
    value="${value#*=}"
    value="$(printf '%s' "$value" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"
  fi

  [ -n "$value" ] || value="$default_value"
  printf '%s' "$value"
}

AP_NAME="${AP_NAME:-$(read_env_value AP_NAME RaspberryPi)}"
AP_PASS="${AP_PASS:-$(read_env_value AP_PASS raspberry)}"

# Return the wireless device name, ignoring wifi-p2p pseudo-devices.
wifi_device() {
  nmcli -t -f DEVICE,TYPE device status 2>/dev/null | awk -F: '$2=="wifi"{print $1; exit}'
}

has_station_connection() {
  local device
  device="$(wifi_device)"
  [ -n "$device" ] || return 1
  nmcli -t -f DEVICE,STATE device status 2>/dev/null | grep -qx "${device}:connected"
}

wifi_radio_on() {
  [ "$(nmcli radio wifi 2>/dev/null)" = "enabled" ]
}

check_internet() {
  ping -q -c 1 -W 1 8.8.8.8 >/dev/null 2>&1
}

start_hotspot() {
  local device
  device="$(wifi_device)"
  if [ -z "$device" ]; then
    echo "No wireless interface found; cannot start hotspot." >&2
    return 1
  fi
  echo "Starting Hotspot on ${device}..."
  sudo nmcli dev wifi hotspot ifname "$device" ssid "$AP_NAME" password "$AP_PASS"
}

if systemctl is-active --quiet NetworkManager; then
  if ! wifi_radio_on; then
    echo "Wi-Fi radio is disabled; skipping hotspot fallback"
  elif has_station_connection; then
    echo "Wi-Fi connected"
    if check_internet; then
      echo "Internet connection is active"
    else
      echo "Internet connection is not available"
      start_hotspot
    fi
  else
    echo "Wi-Fi is not connected"
    start_hotspot
  fi
else
  echo "NetworkManager is not active"
  start_hotspot
fi

# Start the webserver (gunicorn is a production WSGI server).
echo "Starting WiPi webserver..."
if [ -f "$SCRIPT_DIR/venv/bin/activate" ]; then
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/venv/bin/activate"
fi
exec gunicorn -b 0.0.0.0:8899 app:app
