# ZanCheck Agent v2.0 - Windows (PowerShell)
# Jalankan: powershell -ExecutionPolicy Bypass -File .\agent-windows.ps1
# Output: zancheck-report.json
$ErrorActionPreference = 'SilentlyContinue'

Write-Host ""
Write-Host "  ==========================================" -ForegroundColor Magenta
Write-Host "   ZanCheck Hardware Agent v2.0 (Windows)   " -ForegroundColor Cyan
Write-Host "  ==========================================" -ForegroundColor Magenta
Write-Host "  Menginspeksi komponen laptop..." -ForegroundColor Gray

function Get-BatteryDetails {
    $result = @{
        present    = $false
        health     = $null
        design_wh  = $null
        full_wh    = $null
        cycles     = $null
        condition  = 'No Battery'
    }

    $batCim = @(Get-CimInstance Win32_Battery)
    if ($batCim.Count -gt 0) { $result.present = $true }

    # Primary method: XML battery report (language-independent & accurate)
    $xmlPath = Join-Path $env:TEMP "zancheck-battery-$PID.xml"
    $null = & powercfg /batteryreport /xml /output $xmlPath 2>$null
    if (Test-Path $xmlPath) {
        try {
            [xml]$xml = Get-Content $xmlPath -Raw
            $batNode = @($xml.BatteryReport.Batteries.Battery) | Select-Object -First 1
            if ($batNode) {
                $result.present = $true
                $design = [double]$batNode.DesignCapacity
                $full   = [double]$batNode.FullChargeCapacity
                $cycles = [int]$batNode.CycleCount
                if ($design -gt 0 -and $full -gt 0) {
                    $result.health    = [math]::Round(($full / $design) * 100, 1)
                    # Values > 200 are typically in mWh; convert to Wh
                    $result.design_wh = if ($design -gt 200) { [math]::Round($design / 1000, 1) } else { [math]::Round($design, 1) }
                    $result.full_wh   = if ($full -gt 200)   { [math]::Round($full / 1000, 1) }   else { [math]::Round($full, 1) }
                }
                if ($cycles -gt 0) { $result.cycles = $cycles }
            }
        } catch {}
        Remove-Item $xmlPath -Force -ErrorAction SilentlyContinue
    }

    # Fallback: WMI BatteryStaticData / BatteryFullChargedCapacity
    if (-not $result.health) {
        $staticCap = Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData | Select-Object -First 1
        $fullCap   = Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object -First 1
        $cycleCim  = Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount | Select-Object -First 1
        if ($staticCap.DesignedCapacity -gt 0 -and $fullCap.FullChargedCapacity -gt 0) {
            $result.present   = $true
            $result.health    = [math]::Round(($fullCap.FullChargedCapacity / $staticCap.DesignedCapacity) * 100, 1)
            $result.design_wh = [math]::Round($staticCap.DesignedCapacity / 1000, 1)
            $result.full_wh   = [math]::Round($fullCap.FullChargedCapacity / 1000, 1)
        }
        if ($cycleCim.CycleCount -gt 0) { $result.cycles = [int]$cycleCim.CycleCount }
    }

    if ($result.present) {
        if ($null -eq $result.health)      { $result.condition = 'Unknown' }
        elseif ($result.health -ge 80)     { $result.condition = 'Normal' }
        elseif ($result.health -ge 65)     { $result.condition = 'Fair' }
        else                               { $result.condition = 'Replace Soon' }
    }
    return $result
}

function Get-ThermalAndFan {
    $zones = @()
    $thermal = @(Get-CimInstance -Namespace root\wmi -ClassName MSAcpi_ThermalZoneTemperature)
    foreach ($t in $thermal) {
        if ($t.CurrentTemperature -gt 0) {
            $tempC = [math]::Round(($t.CurrentTemperature / 10) - 273.15, 1)
            if ($tempC -gt 0 -and $tempC -lt 130) {
                $zones += [pscustomobject]@{ zone = $t.InstanceName; temp_c = $tempC }
            }
        }
    }

    # Fallback: Win32_PerfFormattedData_Counters_ThermalZoneInformation
    if ($zones.Count -eq 0) {
        $perfThermal = @(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation)
        foreach ($pt in $perfThermal) {
            if ($pt.HighPrecisionTemperature -gt 0) {
                $tempC = [math]::Round(($pt.HighPrecisionTemperature / 10) - 273.15, 1)
                if ($tempC -gt 0 -and $tempC -lt 130) {
                    $zones += [pscustomobject]@{ zone = $pt.Name; temp_c = $tempC }
                }
            } elseif ($pt.Temperature -gt 273) {
                $tempC = [math]::Round($pt.Temperature - 273.15, 1)
                if ($tempC -gt 0 -and $tempC -lt 130) {
                    $zones += [pscustomobject]@{ zone = $pt.Name; temp_c = $tempC }
                }
            }
        }
    }

    $winFans = @(Get-CimInstance Win32_Fan)
    $fanError = [bool]($winFans | Where-Object { $_.Status -and $_.Status -notin @('OK', 'Degraded') -and $_.ConfigManagerErrorCode -ne 0 })
    $maxTemp = if ($zones.Count -gt 0) { ($zones | Measure-Object -Property temp_c -Maximum).Maximum } else { $null }
    $detected = ($zones.Count -gt 0) -or ($winFans.Count -gt 0)
    # Only mark abnormal when there is genuine thermal throttling (>90C) or hardware fan error!
    $abnormal = $fanError -or ($null -ne $maxTemp -and $maxTemp -gt 90)

    return @{
        detected = [bool]$detected
        abnormal = [bool]$abnormal
        max_temp = $maxTemp
        zones    = $zones
    }
}

$cs   = Get-CimInstance Win32_ComputerSystem
$os   = Get-CimInstance Win32_OperatingSystem
$bios = Get-CimInstance Win32_BIOS
$cpu  = @(Get-CimInstance Win32_Processor) | Select-Object -First 1
$gpusRaw = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -notmatch 'Basic Display|Remote|Virtual' })

$gpuList = @()
foreach ($g in $gpusRaw) {
    $vramGb = if ($g.AdapterRAM -gt 0) { [math]::Round($g.AdapterRAM / 1GB, 1) } else { $null }
    $gpuList += [pscustomobject]@{ name = $g.Name.Trim(); vram_gb = $vramGb }
}
$primaryGpu = if ($gpuList.Count -gt 0) { ($gpuList | ForEach-Object { $_.name }) -join ' + ' } else { 'Integrated Graphics' }

# RAM inspection
$ramSticks = @(Get-CimInstance Win32_PhysicalMemory)
$ramTotalBytes = ($ramSticks | Measure-Object -Property Capacity -Sum).Sum
$ramGb = if ($ramTotalBytes -gt 0) { [math]::Round($ramTotalBytes / 1GB, 0) } else { [math]::Round($cs.TotalPhysicalMemory / 1GB, 0) }
$firstRam = $ramSticks | Select-Object -First 1
$ramType = if ($firstRam) {
    switch ([int]$firstRam.SMBIOSMemoryType) {
        20 { 'DDR' }
        21 { 'DDR2' }
        24 { 'DDR3' }
        26 { 'DDR4' }
        29 { 'LPDDR3' }
        30 { 'LPDDR4' }
        34 { 'DDR5' }
        35 { 'LPDDR5' }
        default { 'DDR4' }
    }
} else { 'Memory' }
$ramSpeed = if ($firstRam.ConfiguredClockSpeed) { [int]$firstRam.ConfiguredClockSpeed } elseif ($firstRam.Speed) { [int]$firstRam.Speed } else { $null }

# Storage & SMART health inspection
$physDisks = @(Get-PhysicalDisk)
$diskList  = @()
$overallStorageType   = 'SSD'
$overallStorageHealth = 'Healthy'

if ($physDisks.Count -gt 0) {
    foreach ($d in $physDisks) {
        $bus   = [string]$d.BusType
        $media = [string]$d.MediaType
        $name  = [string]$d.FriendlyName
        $dtype = if ($bus -eq 'NVMe' -or $name -match 'NVMe') { 'NVMe' }
                 elseif ($media -eq 'SSD' -or $name -match 'SSD') { 'SSD' }
                 elseif ($media -eq 'HDD') { 'HDD' }
                 else { 'SSD' }
        $hlth  = if ($d.HealthStatus) { [string]$d.HealthStatus } else { 'Healthy' }
        $szGb  = if ($d.Size -gt 0) { [math]::Round($d.Size / 1GB, 0) } else { 0 }
        $diskList += [pscustomobject]@{ model = $name.Trim(); type = $dtype; size_gb = $szGb; health = $hlth }
    }
    # Primary boot disk type determines storage_type; flag HDD only if ALL disks are HDD
    if (@($diskList | Where-Object { $_.type -in @('NVMe', 'SSD') }).Count -eq 0 -and @($diskList | Where-Object { $_.type -eq 'HDD' }).Count -gt 0) {
        $overallStorageType = 'HDD'
    } elseif (@($diskList | Where-Object { $_.type -eq 'NVMe' }).Count -gt 0) {
        $overallStorageType = 'NVMe'
    }
    if ($diskList | Where-Object { $_.health -notin @('Healthy', 'OK') }) {
        $overallStorageHealth = 'Warning'
    }
} else {
    $wmiDisks = @(Get-CimInstance Win32_DiskDrive)
    foreach ($d in $wmiDisks) {
        $dtype = if ($d.Model -match 'NVMe') { 'NVMe' } elseif ($d.MediaType -match 'SSD' -or $d.Model -match 'SSD') { 'SSD' } else { 'HDD' }
        $hlth  = if ($d.Status -eq 'OK') { 'Healthy' } else { 'Warning' }
        $szGb  = if ($d.Size -gt 0) { [math]::Round($d.Size / 1GB, 0) } else { 0 }
        $diskList += [pscustomobject]@{ model = ([string]$d.Model).Trim(); type = $dtype; size_gb = $szGb; health = $hlth }
    }
    if (@($diskList | Where-Object { $_.type -in @('NVMe', 'SSD') }).Count -eq 0 -and $diskList.Count -gt 0) {
        $overallStorageType = 'HDD'
    }
}

# Connectivity & Hardware Device Manager checks (distinguish adapter present vs connected!)
$netAdapters = @(Get-NetAdapter -Physical)
$wifiAdapter = $netAdapters | Where-Object { $_.InterfaceDescription -match 'Wi-Fi|Wireless|802\.11|WLAN' -or $_.Name -match 'Wi-Fi|WLAN' } | Select-Object -First 1
$lanAdapter  = $netAdapters | Where-Object { $_.InterfaceDescription -match 'Ethernet|GbE|LAN|Realtek PCIe|Intel\(R\) Ethernet' -and $_.InterfaceDescription -notmatch 'Bluetooth|Virtual' } | Select-Object -First 1

$pnpAll      = @(Get-PnpDevice)
$btDevices   = @($pnpAll | Where-Object { $_.Class -eq 'Bluetooth' })
$usbDevices  = @($pnpAll | Where-Object { $_.Class -match 'USB' })
$errorDevs   = @($pnpAll | Where-Object { $_.Status -eq 'Error' -and $_.FriendlyName } | Select-Object -ExpandProperty FriendlyName -Unique)

$wifiOk = if ($wifiAdapter) { $wifiAdapter.Status -ne 'Not Present' } else {
    [bool]($pnpAll | Where-Object { $_.Class -eq 'Net' -and $_.FriendlyName -match 'Wi-Fi|Wireless|802\.11|WLAN' -and $_.Status -eq 'OK' })
}
$wifiConnected = [bool]($wifiAdapter -and $wifiAdapter.Status -eq 'Up')
$btOk  = [bool]($btDevices | Where-Object { $_.Status -eq 'OK' })
$lanOk = if ($lanAdapter) { $true } else { $null }
$usbOk = ($usbDevices.Count -gt 0) -and (@($usbDevices | Where-Object { $_.Status -eq 'Error' }).Count -eq 0)

$batInfo = Get-BatteryDetails
$fanInfo = Get-ThermalAndFan
$uptimeHours = if ($os.LastBootUpTime) { [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1) } else { $null }

$report = [ordered]@{
    model             = if ($cs.Model) { $cs.Model.Trim() } else { 'Windows Laptop' }
    manufacturer      = if ($cs.Manufacturer) { $cs.Manufacturer.Trim() } else { 'Unknown' }
    serial            = if ($bios.SerialNumber) { $bios.SerialNumber.Trim() } else { $null }
    os                = if ($os.Caption) { "$($os.Caption.Trim()) ($($os.BuildNumber))" } else { 'Windows' }
    cpu               = if ($cpu.Name) { $cpu.Name.Trim() } else { 'Unknown CPU' }
    cpu_cores         = if ($cpu.NumberOfCores) { [int]$cpu.NumberOfCores } else { $null }
    cpu_threads       = if ($cpu.NumberOfLogicalProcessors) { [int]$cpu.NumberOfLogicalProcessors } else { $null }
    gpu               = $primaryGpu
    gpus              = $gpuList
    ram_gb            = $ramGb
    ram_type          = $ramType
    ram_speed         = $ramSpeed
    ram_slots_used    = $ramSticks.Count
    storage_type      = $overallStorageType
    storage_health    = $overallStorageHealth
    disks             = $diskList
    battery_present   = $batInfo.present
    battery_health    = $batInfo.health
    battery_design_wh = $batInfo.design_wh
    battery_full_wh   = $batInfo.full_wh
    battery_cycles    = $batInfo.cycles
    battery_condition = $batInfo.condition
    wifi              = [bool]$wifiOk
    wifi_connected    = [bool]$wifiConnected
    bluetooth         = [bool]$btOk
    lan               = $lanOk
    usb_ok            = [bool]$usbOk
    pnp_errors        = $errorDevs
    fan_detected      = $fanInfo.detected
    fan_abnormal      = $fanInfo.abnormal
    max_temp_c        = $fanInfo.max_temp
    fan_zones         = $fanInfo.zones
    uptime_hours      = $uptimeHours
    timestamp         = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    agent             = 'ZanCheck-Windows v2.0'
}

$json = $report | ConvertTo-Json -Depth 6
Set-Clipboard -Value $json -ErrorAction SilentlyContinue

if ($ZanSyncUrl) {
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $null = Invoke-RestMethod -Method Post -Uri $ZanSyncUrl -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 12
        Write-Host ""
        Write-Host "  [AUTO-SYNC OK] Data berhasil dikirim otomatis ke tab browser ZanCheck!" -ForegroundColor Green
        Write-Host "  Silakan kembali ke browser lo, skor langsung tampil otomatis." -ForegroundColor Cyan
        Start-Sleep -Seconds 2
    } catch {
        Write-Host ""
        Write-Host "  [INFO] Gagal auto-sync ke server, tapi data sudah disalin ke Clipboard!" -ForegroundColor Yellow
        Write-Host "  Tinggal klik 'Tempel dari Clipboard' di web ZanCheck." -ForegroundColor Yellow
        Start-Sleep -Seconds 4
    }
} else {
    $outDir  = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $outFile = Join-Path $outDir 'zancheck-report.json'
    [System.IO.File]::WriteAllText($outFile, $json, [System.Text.UTF8Encoding]::new($false))
    Write-Host ""
    Write-Host "  [OK] Laporan disalin ke Clipboard & disimpan di: $outFile" -ForegroundColor Green
    Write-Host "  Klik 'Tempel dari Clipboard' atau upload JSON di ZanCheck Web!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host $json
}
