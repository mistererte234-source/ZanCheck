# ZanCheck Agent - Windows (PowerShell)
# Output: zancheck-report.json
$ErrorActionPreference = 'SilentlyContinue'

function Get-BatteryHealth {
    $report = powercfg /batteryreport /output "$env:TEMP\battery-report.html" /duration 1
    Start-Sleep -Milliseconds 500
    $html = Get-Content "$env:TEMP\battery-report.html" -Raw -ErrorAction SilentlyContinue
    if ($html -match 'DESIGN CAPACITY</span></td><td>([\d,]+)') { $design = [int]($matches[1] -replace ',','') }
    if ($html -match 'FULL CHARGE CAPACITY</span></td><td>([\d,]+)') { $full = [int]($matches[1] -replace ',','') }
    if ($design -and $full) { return [math]::Round(($full / $design) * 100, 1) }
    $bat = Get-CimInstance Win32_Battery
    if ($bat.DesignCapacity -and $bat.FullChargeCapacity) { return [math]::Round(($bat.FullChargeCapacity / $bat.DesignCapacity) * 100, 1) }
    return $null
}

function Get-FanStatus {
    # Basic thermal / fan check (WMI limited on most laptops)
    $thermal = Get-CimInstance -Namespace root\wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue
    $fans = @()
    if ($thermal) {
        foreach ($t in $thermal) {
            $tempC = [math]::Round(($t.CurrentTemperature / 10) - 273.15, 1)
            $fans += @{ zone = $t.InstanceName; temp_c = $tempC }
        }
    }
    # Flag if any zone very hot or no data
    $abnormal = $false
    if ($fans.Count -eq 0) { $abnormal = $true }
    elseif ($fans | Where-Object { $_.temp_c -gt 90 }) { $abnormal = $true }
    return @{ detected = ($fans.Count -gt 0); abnormal = $abnormal; zones = $fans }
}

$cs = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$gpu = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -notmatch 'Basic' } | Select-Object -First 1
$ram = Get-CimInstance Win32_PhysicalMemory
$disks = Get-CimInstance Win32_DiskDrive
$net = Get-NetAdapter

$ramTotal = [math]::Round(($ram | Measure-Object -Property Capacity -Sum).Sum / 1GB, 0)
$ramType = switch ($ram[0].SMBIOSMemoryType) { 26 {'DDR4'} 34 {'DDR5'} default {'DDR'} }
$storageType = if ($disks | Where-Object { $_.MediaType -match 'SSD' -or $_.Model -match 'NVMe|SSD' }) { 'SSD' } else { 'HDD' }
$wifi = $net | Where-Object { $_.InterfaceDescription -match 'Wi-Fi|Wireless' -and $_.Status -eq 'Up' }
$bt = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object Status -eq 'OK'
$lan = $net | Where-Object { $_.InterfaceDescription -match 'Ethernet|LAN' -and $_.Status -eq 'Up' }

$fanInfo = Get-FanStatus

$report = [ordered]@{
    model = $cs.Model
    manufacturer = $cs.Manufacturer
    serial = $bios.SerialNumber
    cpu = $cpu.Name.Trim()
    gpu = $gpu.Name
    ram_gb = $ramTotal
    ram_type = $ramType
    ram_speed = $ram[0].Speed
    storage_type = $storageType
    battery_health = Get-BatteryHealth
    wifi = [bool]$wifi
    bluetooth = [bool]$bt
    lan = [bool]$lan
    fan_detected = $fanInfo.detected
    fan_abnormal = $fanInfo.abnormal
    fan_zones = $fanInfo.zones
    timestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    agent = 'ZanCheck-Windows'
}

$json = $report | ConvertTo-Json -Depth 6
$json | Out-File -FilePath "$PSScriptRoot\zancheck-report.json" -Encoding UTF8
Write-Host "Report generated: zancheck-report.json" -ForegroundColor Green
Write-Host $json