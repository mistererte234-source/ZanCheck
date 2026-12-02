#!/bin/bash
# ZanCheck Agent - macOS
OUT="zancheck-report.json"
MODEL=$(system_profiler SPHardwareDataType | awk -F': ' '/Model Name/ {print $2}' | xargs)
SERIAL=$(system_profiler SPHardwareDataType | awk -F': ' '/Serial Number/ {print $2}' | xargs)
CPU=$(sysctl -n machdep.cpu.brand_string)
RAM_GB=$(system_profiler SPHardwareDataType | awk -F': ' '/Memory/ {print $2}' | sed 's/ GB//')
BATTERY_HEALTH=""
if command -v ioreg >/dev/null; then
  DESIGN=$(ioreg -r -c AppleSmartBattery | grep '"DesignCapacity"' | awk '{print $3}')
  FULL=$(ioreg -r -c AppleSmartBattery | grep '"AppleRawMaxCapacity"' | awk '{print $3}')
  if [[ -n "$DESIGN" && -n "$FULL" && "$DESIGN" -gt 0 ]]; then
    BATTERY_HEALTH=$(echo "scale=1; $FULL * 100 / $DESIGN" | bc)
  fi
fi
STORAGE_TYPE="SSD"
if diskutil list | grep -q "HDD\|Rotational"; then STORAGE_TYPE="HDD"; fi
WIFI_STATUS="true"
WIFI=$(networksetup -listallhardwareports | grep -A1 "Wi-Fi" | grep "Device" | awk '{print $2}')
if [[ -z "$WIFI" ]]; then WIFI_STATUS="false"; fi
BT="true"
if ! system_profiler SPBluetoothDataType | grep -q "Bluetooth"; then BT="false"; fi
cat > "$OUT" <<EOF
{
  "model": "$MODEL",
  "serial": "$SERIAL",
  "cpu": "$CPU",
  "ram_gb": $RAM_GB,
  "storage_type": "$STORAGE_TYPE",
  "battery_health": ${BATTERY_HEALTH:-null},
  "wifi": $WIFI_STATUS,
  "bluetooth": $BT,
  "timestamp": "$(date '+%Y-%m-%d %H:%M')",
  "agent": "ZanCheck-macOS"
}
EOF
echo "Report generated: $OUT"
cat "$OUT"