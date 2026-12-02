#!/bin/bash
# ZanCheck Hardware Agent v3.1 - macOS (Full Spec & Health Inspector)
set -u
OUT="zancheck-report.json"

echo ""
echo "  ================================================"
echo "   ZanCheck Deep Hardware Agent v3.1 (macOS)      "
echo "  ================================================"
echo "  Mengekstrak spesifikasi lengkap MacBook..."

HW_INFO=$(system_profiler SPHardwareDataType 2>/dev/null)
PWR_INFO=$(system_profiler SPPowerDataType 2>/dev/null)
DISP_INFO=$(system_profiler SPDisplaysDataType 2>/dev/null)
MEM_INFO=$(system_profiler SPMemoryDataType 2>/dev/null)
CAM_INFO=$(system_profiler SPCameraDataType 2>/dev/null)

MODEL_NAME=$(echo "$HW_INFO" | awk -F': ' '/Model Name/ {print $2; exit}' | xargs)
MODEL_ID=$(echo "$HW_INFO" | awk -F': ' '/Model Identifier/ {print $2; exit}' | xargs)
MODEL="${MODEL_NAME:-MacBook}"
[[ -n "${MODEL_ID:-}" ]] && MODEL="$MODEL ($MODEL_ID)"

SERIAL=$(echo "$HW_INFO" | awk -F': ' '/Serial Number/ {print $2; exit}' | xargs)
FIRMWARE=$(echo "$HW_INFO" | awk -F': ' '/System Firmware Version/ {print $2; exit}' | xargs)
OS_VER="macOS $(sw_vers -productVersion 2>/dev/null || echo 'Unknown') (Build $(sw_vers -buildVersion 2>/dev/null || echo ''))"

CHIP=$(echo "$HW_INFO" | awk -F': ' '/Chip:/ {print $2; exit}' | xargs)
if [[ -n "$CHIP" ]]; then
  CPU="$CHIP"
  RAM_TYPE=$(echo "$MEM_INFO" | awk -F': ' '/Type:/ {print $2; exit}' | xargs)
  [[ -z "$RAM_TYPE" ]] && RAM_TYPE="Unified Memory (LPDDR5/LPDDR4X)"
  RAM_FF="Apple Silicon Unified (On-Package)"
else
  CPU=$(sysctl -n machdep.cpu.brand_string 2>/dev/null | xargs)
  [[ -z "$CPU" ]] && CPU=$(echo "$HW_INFO" | awk -F': ' '/Processor Name/ {print $2; exit}' | xargs)
  RAM_TYPE=$(echo "$MEM_INFO" | awk -F': ' '/Type:/ {print $2; exit}' | xargs)
  [[ -z "$RAM_TYPE" ]] && RAM_TYPE="LPDDR / DDR4"
  RAM_FF="Onboard / SODIMM"
fi

RAM_SPEED=$(echo "$MEM_INFO" | awk -F': ' '/Speed:/ {print $2; exit}' | grep -oE '[0-9]+' | head -1)
[[ -z "$RAM_SPEED" ]] && RAM_SPEED="null"
RAM_MFG=$(echo "$MEM_INFO" | awk -F': ' '/Manufacturer:/ {print $2; exit}' | xargs)

CORES=$(sysctl -n hw.physicalcpu 2>/dev/null || echo "null")
THREADS=$(sysctl -n hw.logicalcpu 2>/dev/null || echo "null")

GPU_NAME=$(echo "$DISP_INFO" | awk -F': ' '/Chipset Model/ {print $2; exit}' | xargs)
GPU_CORES=$(echo "$DISP_INFO" | awk -F': ' '/Total Number of Cores/ {print $2; exit}' | xargs)
VRAM_STR=$(echo "$DISP_INFO" | awk -F': ' '/VRAM/ {print $2; exit}' | xargs)
DISP_RES=$(echo "$DISP_INFO" | awk -F': ' '/Resolution/ {print $2; exit}' | xargs)
GPU_FULL="${GPU_NAME:-${CHIP:-Apple GPU}}"
[[ -n "$GPU_CORES" ]] && GPU_FULL="$GPU_FULL ($GPU_CORES-Core GPU)"
[[ -n "$VRAM_STR" ]] && GPU_FULL="$GPU_FULL ($VRAM_STR)"

MEM_BYTES=$(sysctl -n hw.memsize 2>/dev/null || echo "0")
if [[ "$MEM_BYTES" -gt 0 ]]; then
  RAM_GB=$(( MEM_BYTES / 1073741824 ))
else
  RAM_GB=$(echo "$HW_INFO" | awk -F': ' '/Memory/ {print $2; exit}' | grep -oE '[0-9]+' | head -1)
  RAM_GB=${RAM_GB:-8}
fi

BAT_PRESENT="false"
BAT_MODEL=""
BAT_MFG="Apple"
BAT_HEALTH="null"
BAT_WEAR="null"
BAT_CYCLES="null"
BAT_CHARGE="null"
BAT_IS_CHG="false"
BAT_CHG_STR="Tidak Terdeteksi"
BAT_COND="Tanpa Baterai"
BAT_DESIGN_WH="null"
BAT_FULL_WH="null"

if echo "$PWR_INFO" | grep -q "Battery Information"; then
  BAT_PRESENT="true"
  BAT_MODEL=$(echo "$PWR_INFO" | awk -F': ' '/Device Name/ {print $2; exit}' | xargs)
  MAX_CAP_PCT=$(echo "$PWR_INFO" | awk -F': ' '/Maximum Capacity/ {print $2; exit}' | tr -d '%' | xargs)
  CYCLES_RAW=$(echo "$PWR_INFO" | awk -F': ' '/Cycle Count/ {print $2; exit}' | grep -oE '[0-9]+' | head -1)
  COND_RAW=$(echo "$PWR_INFO" | awk -F': ' '/Condition/ {print $2; exit}' | xargs)
  CHG_PCT_RAW=$(echo "$PWR_INFO" | awk -F': ' '/State of Charge/ {print $2; exit}' | grep -oE '[0-9]+' | head -1)
  AC_CONN=$(echo "$PWR_INFO" | awk -F': ' '/Connected:/ {print $2; exit}' | xargs)

  [[ -n "$CYCLES_RAW" ]] && BAT_CYCLES="$CYCLES_RAW"
  [[ -n "$COND_RAW" ]] && BAT_COND="$COND_RAW"
  [[ -n "$CHG_PCT_RAW" ]] && BAT_CHARGE="$CHG_PCT_RAW"
  if [[ "$AC_CONN" == "Yes" ]]; then
    BAT_IS_CHG="true"
    BAT_CHG_STR="Sedang Charging / AC Terpasang"
  else
    BAT_IS_CHG="false"
    BAT_CHG_STR="Mode Baterai (Tidak Dicharge)"
  fi

  if [[ -n "$MAX_CAP_PCT" && "$MAX_CAP_PCT" =~ ^[0-9]+$ ]]; then
    BAT_HEALTH="$MAX_CAP_PCT"
    BAT_WEAR=$(( 100 - MAX_CAP_PCT ))
  fi
fi

if command -v ioreg >/dev/null 2>&1; then
  IOREG_BAT=$(ioreg -r -c AppleSmartBattery 2>/dev/null)
  if [[ -n "$IOREG_BAT" ]]; then
    BAT_PRESENT="true"
    DESIGN_MAH=$(echo "$IOREG_BAT" | awk -F'= ' '/"DesignCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    RAW_MAX_MAH=$(echo "$IOREG_BAT" | awk -F'= ' '/"AppleRawMaxCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    MAX_MAH=$(echo "$IOREG_BAT" | awk -F'= ' '/"MaxCapacity" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    VOLT_MV=$(echo "$IOREG_BAT" | awk -F'= ' '/"Voltage" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    IO_CYCLES=$(echo "$IOREG_BAT" | awk -F'= ' '/"CycleCount" =/ {print $2; exit}' | grep -oE '^[0-9]+')
    IO_DEV=$(echo "$IOREG_BAT" | awk -F'= ' '/"DeviceName" =/ {print $2; exit}' | tr -d '"' | xargs)

    [[ -z "$BAT_MODEL" && -n "$IO_DEV" ]] && BAT_MODEL="$IO_DEV"
    [[ "$BAT_CYCLES" == "null" && -n "$IO_CYCLES" ]] && BAT_CYCLES="$IO_CYCLES"

    USE_MAX="${RAW_MAX_MAH:-$MAX_MAH}"
    if [[ "$BAT_HEALTH" == "null" && -n "$DESIGN_MAH" && -n "$USE_MAX" && "$DESIGN_MAH" -gt 200 ]]; then
      BAT_HEALTH=$(awk "BEGIN { h=($USE_MAX/$DESIGN_MAH)*100; if(h>100)h=100; printf \"%.1f\", h }")
      BAT_WEAR=$(awk "BEGIN { printf \"%.1f\", 100 - $BAT_HEALTH }")
    fi
    if [[ -n "$DESIGN_MAH" && "$DESIGN_MAH" -gt 200 && -n "$VOLT_MV" && "$VOLT_MV" -gt 5000 ]]; then
      BAT_DESIGN_WH=$(awk "BEGIN { printf \"%.1f\", ($DESIGN_MAH * $VOLT_MV) / 1000000 }")
      if [[ -n "$USE_MAX" && "$USE_MAX" -gt 200 ]]; then
        BAT_FULL_WH=$(awk "BEGIN { printf \"%.1f\", ($USE_MAX * $VOLT_MV) / 1000000 }")
      fi
    fi
  fi
fi

STORAGE_TYPE="NVMe"
DISK_INFO=$(diskutil info disk0 2>/dev/null)
if echo "$DISK_INFO" | grep -qi "Solid State: *No"; then
  STORAGE_TYPE="HDD"
elif ! echo "$DISK_INFO" | grep -qi "NVMe\|Apple Fabric"; then
  STORAGE_TYPE="SSD"
fi
SMART_RAW=$(echo "$DISK_INFO" | awk -F': ' '/SMART Status/ {print $2; exit}' | xargs)
STORAGE_HEALTH="Healthy"
[[ -n "$SMART_RAW" && "$SMART_RAW" != "Verified" && "$SMART_RAW" != "Not Supported" ]] && STORAGE_HEALTH="Warning"

DISK_SIZE_BYTES=$(echo "$DISK_INFO" | grep "Disk Size" | grep -oE '\([0-9]+ Bytes\)' | grep -oE '[0-9]+' | head -1)
DISK_SIZE_GB=0
DISK_SIZE_GIB=0
if [[ -n "${DISK_SIZE_BYTES:-}" && "$DISK_SIZE_BYTES" -gt 0 ]]; then
  DISK_SIZE_GB=$(( DISK_SIZE_BYTES / 1000000000 ))
  DISK_SIZE_GIB=$(( DISK_SIZE_BYTES / 1073741824 ))
fi
DISK_MODEL=$(echo "$DISK_INFO" | awk -F': ' '/Device \/ Media Name/ {print $2; exit}' | xargs)
[[ -z "$DISK_MODEL" ]] && DISK_MODEL="Apple Internal SSD"

WIFI_PORT=$(networksetup -listallhardwareports 2>/dev/null | awk '/Wi-Fi|AirPort/{getline; print $2; exit}')
WIFI_OK="false"
[[ -n "$WIFI_PORT" ]] && WIFI_OK="true"

BT_OK="false"
system_profiler SPBluetoothDataType 2>/dev/null | grep -qi "Bluetooth\|Address\|State" && BT_OK="true"
WEBCAM_NAME=$(echo "$CAM_INFO" | awk -F': ' '/Model ID/ {print $2; exit}' | xargs)
[[ -z "$WEBCAM_NAME" ]] && WEBCAM_NAME="FaceTime HD Camera"

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

read -r -d '' JSON_PAYLOAD <<EOF || true
{
  "model": "$(json_escape "$MODEL")",
  "manufacturer": "Apple Inc.",
  "serial": "$(json_escape "${SERIAL:-Unknown}")",
  "bios": "$(json_escape "${FIRMWARE:-Apple Firmware}")",
  "os": "$(json_escape "$OS_VER")",
  "os_arch": "$(uname -m)",
  "cpu": "$(json_escape "${CPU:-Apple Silicon}")",
  "cpu_cores": $CORES,
  "cpu_threads": $THREADS,
  "gpu": "$(json_escape "$GPU_FULL")",
  "gpus": [
    {
      "name": "$(json_escape "$GPU_FULL")",
      "kind": "Apple Integrated / Unified GPU",
      "vram_gb": $RAM_GB,
      "shared_gb": $RAM_GB,
      "driver": "macOS Metal"
    }
  ],
  "display": {
    "resolution": "$(json_escape "${DISP_RES:-Retina Display}")",
    "panel_brand": "Apple Retina Display"
  },
  "ram_gb": $RAM_GB,
  "ram_type": "$(json_escape "$RAM_TYPE")",
  "ram_form_factor": "$(json_escape "$RAM_FF")",
  "ram_channel": "Unified / Dual Channel",
  "ram_speed": $RAM_SPEED,
  "ram_modules": [
    {
      "slot": "On-Package",
      "size_gb": $RAM_GB,
      "type": "$(json_escape "$RAM_TYPE")",
      "form_factor": "$(json_escape "$RAM_FF")",
      "brand": "$(json_escape "${RAM_MFG:-Apple}")",
      "part": "-"
    }
  ],
  "storage_type": "$STORAGE_TYPE",
  "storage_health": "$STORAGE_HEALTH",
  "disks": [
    {
      "model": "$(json_escape "$DISK_MODEL")",
      "type": "$STORAGE_TYPE",
      "interface": "Apple Fabric NVMe",
      "size_gb": $DISK_SIZE_GB,
      "size_gib": $DISK_SIZE_GIB,
      "size_label": "${DISK_SIZE_GB} GB (${DISK_SIZE_GIB} GiB)",
      "health": "$STORAGE_HEALTH"
    }
  ],
  "battery_present": $BAT_PRESENT,
  "battery_model": "$(json_escape "${BAT_MODEL:-Apple Smart Battery}")",
  "battery_manufacturer": "Apple",
  "battery_chemistry": "Lithium-Polymer (Li-Po)",
  "battery_health": $BAT_HEALTH,
  "battery_wear_pct": $BAT_WEAR,
  "battery_design_wh": $BAT_DESIGN_WH,
  "battery_full_wh": $BAT_FULL_WH,
  "battery_cycles": $BAT_CYCLES,
  "battery_charge_pct": $BAT_CHARGE,
  "battery_charging_str": "$(json_escape "$BAT_CHG_STR")",
  "battery_is_charging": $BAT_IS_CHG,
  "battery_condition": "$(json_escape "$BAT_COND")",
  "wifi": $WIFI_OK,
  "wifi_name": "Apple AirPort Wi-Fi (${WIFI_PORT:-en0})",
  "bluetooth": $BT_OK,
  "webcam_name": "$(json_escape "$WEBCAM_NAME")",
  "audio_name": "Apple Built-in Audio",
  "usb_ok": true,
  "pnp_errors": [],
  "fan_detected": false,
  "fan_abnormal": false,
  "timestamp": "$(date '+%Y-%m-%d %H:%M:%S')",
  "agent": "ZanCheck-macOS v3.1"
}
EOF

if command -v pbcopy >/dev/null 2>&1; then
  printf '%s' "$JSON_PAYLOAD" | pbcopy
fi

if [[ -n "${ZAN_SYNC_URL:-}" ]]; then
  if curl -fsS -X POST "$ZAN_SYNC_URL" -H "Content-Type: application/json" --data-binary "$JSON_PAYLOAD" >/dev/null; then
    echo ""
    echo "  [AUTO-SYNC SUKSES] Spesifikasi lengkap terkirim ke browser ZanCheck!"
    echo "  Silakan kembali ke tab browser lo."
    echo ""
  else
    echo ""
    echo "  [INFO] Data sudah disalin otomatis ke Clipboard (pbcopy)!"
    echo "  Tinggal klik 'Tempel Clipboard' di web ZanCheck."
  fi
else
  printf '%s\n' "$JSON_PAYLOAD" > "$OUT"
  echo ""
  echo "  [OK] Laporan disalin ke Clipboard & disimpan di: $OUT"
  echo ""
  cat "$OUT"
fi
