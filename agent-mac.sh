#!/bin/bash
# ZanCheck Agent v2.0 - macOS (Intel & Apple Silicon)
# Jalankan: bash agent-mac.sh
# Output: zancheck-report.json

set -u
OUT="zancheck-report.json"

echo ""
echo "  =========================================="
echo "   ZanCheck Hardware Agent v2.0 (macOS)     "
echo "  =========================================="
echo "  Menginspeksi komponen MacBook..."

HW_INFO=$(system_profiler SPHardwareDataType 2>/dev/null)
PWR_INFO=$(system_profiler SPPowerDataType 2>/dev/null)
DISP_INFO=$(system_profiler SPDisplaysDataType 2>/dev/null)

MODEL_NAME=$(echo "$HW_INFO" | awk -F': ' '/Model Name/ {print $2; exit}' | xargs)
MODEL_ID=$(echo "$HW_INFO" | awk -F': ' '/Model Identifier/ {print $2; exit}' | xargs)
MODEL="${MODEL_NAME:-Mac}"
if [[ -n "${MODEL_ID:-}" ]]; then MODEL="$MODEL ($MODEL_ID)"; fi

SERIAL=$(echo "$HW_INFO" | awk -F': ' '/Serial Number/ {print $2; exit}' | xargs)
OS_VER="macOS $(sw_vers -productVersion 2>/dev/null || echo 'Unknown') ($(sw_vers -buildVersion 2>/dev/null || echo ''))"

# Apple Silicon uses "Chip:", Intel uses "Processor Name:" / machdep.cpu.brand_string
CHIP=$(echo "$HW_INFO" | awk -F': ' '/Chip:/ {print $2; exit}' | xargs)
if [[ -n "$CHIP" ]]; then
  CPU="$CHIP"
  RAM_TYPE="Unified"
else
  CPU=$(sysctl -n machdep.cpu.brand_string 2>/dev/null | xargs)
  [[ -z "$CPU" ]] && CPU=$(echo "$HW_INFO" | awk -F': ' '/Processor Name/ {print $2; exit}' | xargs)
  RAM_TYPE="LPDDR"
fi

CORES=$(sysctl -n hw.physicalcpu 2>/dev/null || echo "null")
THREADS=$(sysctl -n hw.logicalcpu 2>/dev/null || echo "null")

GPU=$(echo "$DISP_INFO" | awk -F': ' '/Chipset Model/ {print $2}' | paste -sd '+' - | sed 's/+/, /g' | xargs)
[[ -z "$GPU" ]] && GPU="${CHIP:-Integrated Graphics}"

MEM_BYTES=$(sysctl -n hw.memsize 2>/dev/null || echo "0")
if [[ "$MEM_BYTES" -gt 0 ]]; then
  RAM_GB=$(( MEM_BYTES / 1073741824 ))
else
  RAM_GB=$(echo "$HW_INFO" | awk -F': ' '/Memory/ {print $2; exit}' | grep -oE '[0-9]+' | head -1)
  RAM_GB=${RAM_GB:-8}
fi

# Battery Health (Apple Silicon Maximum Capacity % + ioreg fallback for Intel)
BAT_PRESENT="false"
BAT_HEALTH="null"
BAT_CYCLES="null"
BAT_COND="No Battery"
BAT_DESIGN_WH="null"
BAT_FULL_WH="null"

if echo "$PWR_INFO" | grep -q "Battery Information"; then
  BAT_PRESENT="true"
  MAX_CAP_PCT=$(echo "$PWR_INFO" | awk -F': ' '/Maximum Capacity/ {print $2; exit}' | tr -d '%' | xargs)
  CYCLES_RAW=$(echo "$PWR_INFO" | awk -F': ' '/Cycle Count/ {print $2; exit}' | grep -oE '[0-9]+' | head -1)
  COND_RAW=$(echo "$PWR_INFO" | awk -F': ' '/Condition/ {print $2; exit}' | xargs)

  [[ -n "$CYCLES_RAW" ]] && BAT_CYCLES="$CYCLES_RAW"
  [[ -n "$COND_RAW" ]] && BAT_COND="$COND_RAW"

  if [[ -n "$MAX_CAP_PCT" && "$MAX_CAP_PCT" =~ ^[0-9]+$ ]]; then
    BAT_HEALTH="$MAX_CAP_PCT"
  fi
fi

if command -v ioreg >/dev/null 2>&1; then
  IOREG_BAT=$(ioreg -r -c AppleSmartBattery 2>/dev/null)
  if [[ -n "$IOREG_BAT" ]]; then
    BAT_PRESENT="true"
    DESIGN_MAH=$(echo "$IOREG_BAT" | awk -F'= ' '/"DesignCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    RAW_MAX_MAH=$(echo "$IOREG_BAT" | awk -F'= ' '/"AppleRawMaxCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    MAX_MAH=$(echo "$IOREG_BAT" | awk -F'= ' '/"MaxCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    NOM_MV=$(echo "$IOREG_BAT" | awk -F'= ' '/"NominalChargeCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    VOLT_MV=$(echo "$IOREG_BAT" | awk -F'= ' '/"Voltage" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    IO_CYCLES=$(echo "$IOREG_BAT" | awk -F'= ' '/"CycleCount" =/ {print $2; exit}' | grep -oE '^[0-9]+')

    [[ "$BAT_CYCLES" == "null" && -n "$IO_CYCLES" ]] && BAT_CYCLES="$IO_CYCLES"

    USE_MAX="${RAW_MAX_MAH:-$MAX_MAH}"
    if [[ "$BAT_HEALTH" == "null" && -n "$DESIGN_MAH" && -n "$USE_MAX" && "$DESIGN_MAH" -gt 200 ]]; then
      BAT_HEALTH=$(awk "BEGIN { printf \"%.1f\", ($USE_MAX / $DESIGN_MAH) * 100 }")
    fi
    if [[ -n "$DESIGN_MAH" && "$DESIGN_MAH" -gt 200 && -n "$VOLT_MV" && "$VOLT_MV" -gt 5000 ]]; then
      BAT_DESIGN_WH=$(awk "BEGIN { printf \"%.1f\", ($DESIGN_MAH * $VOLT_MV) / 1000000 }")
      if [[ -n "$USE_MAX" && "$USE_MAX" -gt 200 ]]; then
        BAT_FULL_WH=$(awk "BEGIN { printf \"%.1f\", ($USE_MAX * $VOLT_MV) / 1000000 }")
      fi
    fi
  fi
fi

# Storage check + SMART status
STORAGE_TYPE="NVMe"
DISK_INFO=$(diskutil info disk0 2>/dev/null)
if echo "$DISK_INFO" | grep -qi "Solid State: *No"; then
  STORAGE_TYPE="HDD"
elif ! echo "$DISK_INFO" | grep -qi "NVMe\|Apple Fabric"; then
  STORAGE_TYPE="SSD"
fi
SMART_RAW=$(echo "$DISK_INFO" | awk -F': ' '/SMART Status/ {print $2; exit}' | xargs)
STORAGE_HEALTH="Healthy"
if [[ -n "$SMART_RAW" && "$SMART_RAW" != "Verified" && "$SMART_RAW" != "Not Supported" ]]; then
  STORAGE_HEALTH="Warning"
fi
DISK_SIZE_BYTES=$(echo "$DISK_INFO" | grep "Disk Size" | grep -oE '\([0-9]+ Bytes\)' | grep -oE '[0-9]+' | head -1)
DISK_SIZE_GB=0
if [[ -n "${DISK_SIZE_BYTES:-}" && "$DISK_SIZE_BYTES" -gt 0 ]]; then
  DISK_SIZE_GB=$(( DISK_SIZE_BYTES / 1000000000 ))
fi
DISK_MODEL=$(echo "$DISK_INFO" | awk -F': ' '/Device \/ Media Name/ {print $2; exit}' | xargs)
[[ -z "$DISK_MODEL" ]] && DISK_MODEL="Apple Internal Storage"

# Connectivity
WIFI_PORT=$(networksetup -listallhardwareports 2>/dev/null | awk '/Wi-Fi|AirPort/{getline; print $2; exit}')
WIFI_OK="false"
[[ -n "$WIFI_PORT" ]] && WIFI_OK="true"

BT_OK="false"
if system_profiler SPBluetoothDataType 2>/dev/null | grep -qi "Bluetooth\|Address\|State"; then
  BT_OK="true"
fi

# Escape strings safely via python3 if available, else sed
json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

read -r -d '' JSON_PAYLOAD <<EOF || true
{
  "model": "$(json_escape "$MODEL")",
  "manufacturer": "Apple",
  "serial": "$(json_escape "${SERIAL:-Unknown}")",
  "os": "$(json_escape "$OS_VER")",
  "cpu": "$(json_escape "${CPU:-Apple Silicon}")",
  "cpu_cores": $CORES,
  "cpu_threads": $THREADS,
  "gpu": "$(json_escape "$GPU")",
  "ram_gb": $RAM_GB,
  "ram_type": "$RAM_TYPE",
  "storage_type": "$STORAGE_TYPE",
  "storage_health": "$STORAGE_HEALTH",
  "disks": [
    {
      "model": "$(json_escape "$DISK_MODEL")",
      "type": "$STORAGE_TYPE",
      "size_gb": $DISK_SIZE_GB,
      "health": "$STORAGE_HEALTH"
    }
  ],
  "battery_present": $BAT_PRESENT,
  "battery_health": $BAT_HEALTH,
  "battery_design_wh": $BAT_DESIGN_WH,
  "battery_full_wh": $BAT_FULL_WH,
  "battery_cycles": $BAT_CYCLES,
  "battery_condition": "$(json_escape "$BAT_COND")",
  "wifi": $WIFI_OK,
  "bluetooth": $BT_OK,
  "usb_ok": true,
  "pnp_errors": [],
  "fan_detected": false,
  "fan_abnormal": false,
  "timestamp": "$(date '+%Y-%m-%d %H:%M')",
  "agent": "ZanCheck-macOS v2.0"
}
EOF

if command -v pbcopy >/dev/null 2>&1; then
  printf '%s' "$JSON_PAYLOAD" | pbcopy
fi

if [[ -n "${ZAN_SYNC_URL:-}" ]]; then
  if curl -fsS -X POST "$ZAN_SYNC_URL" -H "Content-Type: application/json" --data-binary "$JSON_PAYLOAD" >/dev/null; then
    echo ""
    echo "  [AUTO-SYNC OK] Data berhasil dikirim otomatis ke tab browser ZanCheck!"
    echo "  Silakan kembali ke browser lo, skor langsung tampil otomatis."
    echo ""
  else
    echo ""
    echo "  [INFO] Gagal auto-sync, tapi data sudah disalin ke Clipboard (pbcopy)!"
    echo "  Tinggal klik 'Tempel dari Clipboard' di web ZanCheck."
  fi
else
  printf '%s\n' "$JSON_PAYLOAD" > "$OUT"
  echo ""
  echo "  [OK] Laporan disalin ke Clipboard & disimpan di: $OUT"
  echo "  Klik 'Tempel dari Clipboard' atau upload $OUT ke ZanCheck Web!"
  echo ""
  cat "$OUT"
fi
