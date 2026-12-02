# ZanCheck Hardware Agent v3.1 - Windows (CPU-Z / HWiNFO Grade Spec & Health Inspector)
$ErrorActionPreference = 'SilentlyContinue'

Write-Host ""
Write-Host "  ================================================" -ForegroundColor Magenta
Write-Host "   ZanCheck Deep Hardware Agent v3.1 (Windows)    " -ForegroundColor Cyan
Write-Host "  ================================================" -ForegroundColor Magenta
Write-Host "  Mengekstrak spesifikasi lengkap komponen laptop..." -ForegroundColor Gray

function Format-MarketingDiskSize([double]$bytes) {
    if ($bytes -le 0) { return @{ gb = 0; gib = 0; label = 'Unknown' } }
    $decimalGb = [math]::Round($bytes / 1000000000, 0)
    $gib       = [math]::Round($bytes / 1GB, 0)
    $mkt = if ($decimalGb -ge 3800 -and $decimalGb -le 4200)     { '4 TB' }
           elseif ($decimalGb -ge 1920 -and $decimalGb -le 2100) { '2 TB' }
           elseif ($decimalGb -ge 960 -and $decimalGb -le 1050)  { '1 TB' }
           elseif ($decimalGb -ge 480 -and $decimalGb -le 530)   { '512 GB' }
           elseif ($decimalGb -ge 240 -and $decimalGb -le 265)   { '256 GB' }
           elseif ($decimalGb -ge 118 -and $decimalGb -le 132)   { '128 GB' }
           else { "$decimalGb GB" }
    return @{ gb = [int]$decimalGb; gib = [int]$gib; label = "$mkt ($gib GiB)" }
}

function Resolve-RamBrand([string]$raw) {
    if (-not $raw) { return 'OEM / Onboard' }
    $clean = $raw.Trim()
    switch -Regex ($clean) {
        '^(80CE|00CE|Samsung)'   { return 'Samsung' }
        '^(80AD|00AD|Hynix|SK)'  { return 'SK Hynix' }
        '^(802C|002C|Micron)'    { return 'Micron' }
        '^(859B|059B|Crucial)'   { return 'Crucial' }
        '^(0198|8198|Kingston)'  { return 'Kingston' }
        '^(029E|Corsair)'        { return 'Corsair' }
        '^(04CD|G\.?Skill)'      { return 'G.Skill' }
        '^(04CB|ADATA)'          { return 'ADATA' }
        '^(8551|Nanya)'          { return 'Nanya' }
        '^(014F|Transcend)'      { return 'Transcend' }
        '^(830B|Team)'           { return 'TeamGroup' }
        '^0+$'                   { return 'Onboard' }
        default                  { return $clean }
    }
}

function Get-BatteryDetails {
    $result = [ordered]@{
        present        = $false
        model          = $null
        manufacturer   = $null
        serial         = $null
        chemistry      = $null
        health         = $null
        wear_pct       = $null
        design_mwh     = $null
        full_mwh       = $null
        design_wh      = $null
        full_wh        = $null
        cycles         = $null
        charge_pct     = $null
        charging_state = 'Tidak Terdeteksi'
        is_charging    = $false
        condition      = 'Tanpa Baterai'
    }

    $batCim = @(Get-CimInstance Win32_Battery) | Select-Object -First 1
    if ($batCim) {
        $result.present = $true
        if ($batCim.Name) { $result.model = $batCim.Name.Trim() }
        if ($null -ne $batCim.EstimatedChargeRemaining) {
            $result.charge_pct = [int]$batCim.EstimatedChargeRemaining
        }
        # Win32_Battery.BatteryStatus: 1 = Discharging (On Battery!), 2 = On AC, 3 = Fully Charged, 6/7/8/9 = Charging
        $st = [int]$batCim.BatteryStatus
        if ($st -eq 1) {
            $result.is_charging    = $false
            $result.charging_state = 'Mode Baterai (Tidak Dicharge)'
        } elseif ($st -in @(2, 6, 7, 8, 9)) {
            $result.is_charging    = $true
            $result.charging_state = if ($result.charge_pct -ge 99) { 'Tercolok Charger (Penuh)' } else { 'Sedang Charging (AC Terpasang)' }
        } elseif ($st -eq 3) {
            $result.is_charging    = $false
            $result.charging_state = 'Penuh 100%'
        } else {
            $result.charging_state = 'Standby'
        }
    }

    # Detailed XML battery report
    $xmlPath = Join-Path $env:TEMP "zancheck-bat-$PID.xml"
    $null = & powercfg /batteryreport /xml /output $xmlPath 2>$null
    if (Test-Path $xmlPath) {
        try {
            [xml]$xml = Get-Content $xmlPath -Raw
            $batNode = @($xml.BatteryReport.Batteries.Battery) | Select-Object -First 1
            if ($batNode) {
                $result.present = $true
                if ($batNode.Id)           { $result.model        = ([string]$batNode.Id).Trim() }
                if ($batNode.Manufacturer) { $result.manufacturer = ([string]$batNode.Manufacturer).Trim() }
                if ($batNode.SerialNumber) { $result.serial       = ([string]$batNode.SerialNumber).Trim() }
                if ($batNode.Chemistry) {
                    $chemRaw = ([string]$batNode.Chemistry).Trim()
                    $result.chemistry = switch -Regex ($chemRaw) {
                        '^(LIon|LION|Li-I)' { 'Lithium-Ion (Li-Ion)' }
                        '^(LiP|LIP|LiPo)'   { 'Lithium-Polymer (Li-Po)' }
                        '^NiMH'             { 'Nickel-Metal Hydride (NiMH)' }
                        default             { $chemRaw }
                    }
                }
                $design = [double]$batNode.DesignCapacity
                $full   = [double]$batNode.FullChargeCapacity
                $cycles = [int]$batNode.CycleCount
                if ($design -gt 0 -and $full -gt 0) {
                    $rawHealth = [math]::Round(($full / $design) * 100, 1)
                    $result.health     = [math]::Min(100.0, $rawHealth)
                    $result.wear_pct   = [math]::Max(0.0, [math]::Round(100.0 - $result.health, 1))
                    $result.design_mwh = if ($design -gt 200) { [int]$design } else { [int]($design * 1000) }
                    $result.full_mwh   = if ($full -gt 200)   { [int]$full }   else { [int]($full * 1000) }
                    $result.design_wh  = [math]::Round($result.design_mwh / 1000, 1)
                    $result.full_wh    = [math]::Round($result.full_mwh / 1000, 1)
                }
                if ($cycles -gt 0) { $result.cycles = $cycles }
            }
        } catch {}
        Remove-Item $xmlPath -Force -ErrorAction SilentlyContinue
    }

    if ($result.present) {
        if ($null -eq $result.health)  { $result.condition = 'Tidak Terbaca' }
        elseif ($result.health -ge 80) { $result.condition = 'Sehat (Normal)' }
        elseif ($result.health -ge 65) { $result.condition = 'Mulai Aus (Fair)' }
        else                           { $result.condition = 'Drop / Disarankan Ganti' }
    }
    return $result
}

function Get-DisplayDetails {
    $vc = @(Get-CimInstance Win32_VideoController | Where-Object { $_.CurrentHorizontalResolution -gt 0 }) | Select-Object -First 1
    $res = if ($vc) { "$($vc.CurrentHorizontalResolution) x $($vc.CurrentVerticalResolution)" } else { $null }
    $hz  = if ($vc.CurrentRefreshRate -gt 0) { [int]$vc.CurrentRefreshRate } else { $null }

    $panelCode  = $null
    $panelBrand = $null
    $monId = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID) | Select-Object -First 1
    if ($monId) {
        $mfg = if ($monId.ManufacturerName) { -join ($monId.ManufacturerName | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ }) } else { '' }
        $prd = if ($monId.ProductCodeID)    { -join ($monId.ProductCodeID    | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ }) } else { '' }
        if ($mfg -or $prd) { $panelCode = "$mfg$prd".Trim() }
        $panelBrand = switch ($mfg.ToUpper()) {
            'CMN' { 'Innolux / Chi Mei' }
            'BOE' { 'BOE Display' }
            'AUO' { 'AU Optronics' }
            'LGD' { 'LG Display' }
            'SDC' { 'Samsung Display' }
            'SEC' { 'Samsung Display' }
            'SHP' { 'Sharp IGZO' }
            'IVO' { 'InfoVision' }
            'CSO' { 'CSOT' }
            default { $null }
        }
    }

    $inch = $null
    $monParam = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBasicDisplayParams) | Select-Object -First 1
    if ($monParam -and $monParam.MaxHorizontalImageSize -gt 15 -and $monParam.MaxVerticalImageSize -gt 10 -and $monParam.MaxHorizontalImageSize -lt 90) {
        $diagCm = [math]::Sqrt([math]::Pow($monParam.MaxHorizontalImageSize, 2) + [math]::Pow($monParam.MaxVerticalImageSize, 2))
        $rawInch = $diagCm / 2.54
        $standards = @(11.6, 12.0, 12.5, 13.3, 13.4, 13.6, 14.0, 14.5, 15.6, 16.0, 17.3, 18.0)
        $closest = $standards | Sort-Object { [math]::Abs($rawInch - $_) } | Select-Object -First 1
        $inch = if ([math]::Abs($rawInch - $closest) -le 0.35) { $closest } else { [math]::Round($rawInch, 1) }
    }

    return [ordered]@{
        resolution  = $res
        refresh_hz  = $hz
        size_inch   = $inch
        panel_id    = $panelCode
        panel_brand = $panelBrand
    }
}

# 1. System, Motherboard & BIOS Identity
$cs   = Get-CimInstance Win32_ComputerSystem
$csp  = Get-CimInstance Win32_ComputerSystemProduct
$bb   = Get-CimInstance Win32_BaseBoard
$bios = Get-CimInstance Win32_BIOS
$os   = Get-CimInstance Win32_OperatingSystem

$rawModel = if ($cs.Model) { $cs.Model.Trim() } else { 'Windows Laptop' }
if ($rawModel -match '^(.+)_([A-Za-z0-9-]+)$') {
    $mPrefix = $matches[1]
    $mSuffix = $matches[2]
    if ($mPrefix -match [regex]::Escape($mSuffix)) { $rawModel = $mPrefix }
}
$friendlyVer = if ($csp.Version -and $csp.Version.Trim() -notin @('None', '1.0', 'Default string', 'To be filled by O.E.M.')) { $csp.Version.Trim() } else { $null }
$fullModel = if ($friendlyVer -and $rawModel -notmatch [regex]::Escape($friendlyVer) -and $cs.Manufacturer -match 'LENOVO') {
    "$friendlyVer ($rawModel)"
} else {
    $rawModel
}

$biosDate = if ($bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') } else { $null }
$biosVer  = if ($bios.SMBIOSBIOSVersion) { "$($bios.SMBIOSBIOSVersion.Trim())$(if ($biosDate) { " ($biosDate)" })" } else { $null }
$boardStr = if ($bb.Product) { "$($bb.Manufacturer) $($bb.Product)".Trim() } else { $null }

# 2. Processor (CPU) Details
$cpu = @(Get-CimInstance Win32_Processor) | Select-Object -First 1
$cpuMaxGhz = if ($cpu.MaxClockSpeed -gt 0) { [math]::Round($cpu.MaxClockSpeed / 1000, 2) } else { $null }
$cpuL2Mb   = if ($cpu.L2CacheSize -gt 0)   { [math]::Round($cpu.L2CacheSize / 1024, 1) }   else { $null }
$cpuL3Mb   = if ($cpu.L3CacheSize -gt 0)   { [math]::Round($cpu.L3CacheSize / 1024, 1) }   else { $null }

# 3. RAM Inspection (Type, FormFactor, Channel, Voltage & Per-Stick Details)
$memArray   = @(Get-CimInstance Win32_PhysicalMemoryArray) | Select-Object -First 1
$totalSlots = if ($memArray.MemoryDevices -gt 0) { [int]$memArray.MemoryDevices } else { $null }
$ramSticks  = @(Get-CimInstance Win32_PhysicalMemory)
$ramTotalBytes = ($ramSticks | Measure-Object -Property Capacity -Sum).Sum
$ramGb = if ($ramTotalBytes -gt 0) { [math]::Round($ramTotalBytes / 1GB, 0) } else { [math]::Round($cs.TotalPhysicalMemory / 1GB, 0) }
$firstRam = $ramSticks | Select-Object -First 1

$ramType = if ($firstRam) {
    switch ([int]$firstRam.SMBIOSMemoryType) {
        20 { 'DDR' }    21 { 'DDR2' }   22 { 'DDR2 FB-DIMM' }
        24 { 'DDR3' }   26 { 'DDR4' }   29 { 'LPDDR3' }
        30 { 'LPDDR4' } 34 { 'DDR5' }   35 { 'LPDDR5' }
        default {
            if ($firstRam.ConfiguredClockSpeed -ge 4800) { 'DDR5 / LPDDR5' }
            elseif ($firstRam.ConfiguredClockSpeed -ge 2133) { 'DDR4' }
            else { 'DDR3 / DDR4' }
        }
    }
} else { 'Onboard Memory' }

$ramFormFactor = if ($firstRam) {
    switch ([int]$firstRam.FormFactor) {
        12 { 'SODIMM (Upgradeable)' }
        13 { 'SOWDIMM' }
        8  { 'DIMM' }
        default { 'Onboard / Soldered' }
    }
} else { 'Unknown' }

$ramSpeed   = if ($firstRam.ConfiguredClockSpeed) { [int]$firstRam.ConfiguredClockSpeed } elseif ($firstRam.Speed) { [int]$firstRam.Speed } else { $null }
$ramVoltage = if ($firstRam.ConfiguredVoltage -gt 100) { "$([math]::Round($firstRam.ConfiguredVoltage / 1000, 2))V" } else { $null }
$ramChannel = if ($ramSticks.Count -ge 2) { 'Dual Channel' } elseif ($ramSticks.Count -eq 1) { 'Single Channel' } else { 'Integrated' }

$ramModules = @()
foreach ($st in $ramSticks) {
    $stGb  = [math]::Round($st.Capacity / 1GB, 0)
    $stSpd = if ($st.ConfiguredClockSpeed) { [int]$st.ConfiguredClockSpeed } else { [int]$st.Speed }
    $ramModules += [pscustomobject]@{
        slot        = if ($st.DeviceLocator) { $st.DeviceLocator.Trim() } else { 'Slot' }
        size_gb     = $stGb
        type        = $ramType
        form_factor = $ramFormFactor
        speed       = $stSpd
        brand       = Resolve-RamBrand ([string]$st.Manufacturer)
        part        = if ($st.PartNumber) { $st.PartNumber.Trim() } else { '-' }
        voltage     = $ramVoltage
    }
}

# 4. Full VGA / GPU Details (Registry 64-bit VRAM + nvidia-smi Temp/VRAM + Shared Memory)
$regVramBytes = @{}
$vidKeys = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue
foreach ($vk in $vidKeys) {
    $p = Get-ItemProperty $vk.PSPath -ErrorAction SilentlyContinue
    if ($p.'DriverDesc' -and $p.'HardwareInformation.qwMemorySize') {
        $regVramBytes[$p.'DriverDesc'.Trim()] = [double]$p.'HardwareInformation.qwMemorySize'
    }
}

$nvTempC = $null
$nvVramMb = $null
$nvDriverShort = $null
$nvsmiCmd = Get-Command nvidia-smi -ErrorAction SilentlyContinue
$nvsmiPath = if ($nvsmiCmd.Source) { $nvsmiCmd.Source } else {
    (Get-ChildItem 'C:\Windows\System32\DriverStore\FileRepository\nv*\nvidia-smi.exe' -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
}
if ($nvsmiPath) {
    $nvOut = & $nvsmiPath --query-gpu=memory.total,driver_version,temperature.gpu --format=csv,noheader,nounits 2>$null | Select-Object -First 1
    if ($nvOut -match '^([\d\.]+),\s*([\d\.]+),\s*([\d\.]+)') {
        $nvVramMb      = [int]$matches[1]
        $nvDriverShort = $matches[2]
        if ([double]$matches[3] -gt 5) { $nvTempC = [double]$matches[3] }
    }
}

$sharedMemGb = [math]::Round($ramGb / 2, 1)
$gpusRaw = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -notmatch 'Basic Display|Remote|Virtual|Parsec|Luminon' })
$gpuList = @()
foreach ($g in $gpusRaw) {
    $gName = $g.Name.Trim()
    $isDedicated = ($gName -match 'NVIDIA|GeForce|RTX|GTX|Quadro|Radeon RX|Arc A\d') -and ($gName -notmatch 'Radeon\(TM\) Graphics$')
    $vramBytes = if ($regVramBytes.ContainsKey($gName)) { $regVramBytes[$gName] }
                 elseif ($isDedicated -and $nvVramMb -gt 0) { [double]$nvVramMb * 1MB }
                 elseif ($g.AdapterRAM -gt 0) { [double]$g.AdapterRAM }
                 else { 0 }
    $vramMb = if ($isDedicated -and $nvVramMb -gt 0) { $nvVramMb } elseif ($vramBytes -gt 0) { [int][math]::Round($vramBytes / 1MB, 0) } else { $null }
    $vramGb = if ($vramMb -ge 512) { [math]::Round($vramMb / 1024, 1) } else { 0.1 }
    $drvDate = if ($g.DriverDate) { $g.DriverDate.ToString('yyyy-MM-dd') } else { $null }
    $drvVer  = if ($isDedicated -and $nvDriverShort) { "$($g.DriverVersion) (NVIDIA $nvDriverShort)" } else { $g.DriverVersion }

    $gpuList += [pscustomobject]@{
        name        = $gName
        kind        = if ($isDedicated) { 'Dedicated / Discrete VGA' } else { 'Integrated GPU' }
        vram_mb     = $vramMb
        vram_gb     = $vramGb
        shared_gb   = $sharedMemGb
        driver      = $drvVer
        driver_date = $drvDate
        temp_c      = if ($isDedicated -and $null -ne $nvTempC) { $nvTempC } else { $null }
    }
}
# Sort Dedicated GPU first
$gpuList = @($gpuList | Sort-Object { if ($_.kind -match 'Dedicated') { 0 } else { 1 } })
$primaryGpu = if ($gpuList.Count -gt 0) {
    ($gpuList | ForEach-Object {
        if ($_.vram_mb -ge 512) { "$($_.name) ($($_.vram_gb) GB VRAM)" } else { $_.name }
    }) -join ' + '
} else { 'Integrated Graphics' }

# 5. Storage & SMART Reliability Inspection (Every Drive!)
$physDisks = @(Get-PhysicalDisk)
$diskList  = @()
$overallStorageType   = 'SSD'
$overallStorageHealth = 'Healthy'

if ($physDisks.Count -gt 0) {
    foreach ($d in $physDisks) {
        $bus   = [string]$d.BusType
        $media = [string]$d.MediaType
        $name  = ([string]$d.FriendlyName).Trim()
        $dtype = if ($bus -eq 'NVMe' -or $name -match 'NVMe|Optane|SN\d{3}|SSDPEK') { 'NVMe' }
                 elseif ($media -eq 'HDD' -or $d.SpindleSpeed -gt 0) { 'HDD' }
                 else { 'SSD' }
        $iface = if ($dtype -eq 'NVMe') { 'PCIe NVMe' }
                 elseif ($dtype -eq 'SSD' -and $bus -in @('SATA', 'RAID', 'ATA')) { 'SATA III SSD' }
                 elseif ($dtype -eq 'HDD') { "SATA HDD$(if ($d.SpindleSpeed) { " $($d.SpindleSpeed) RPM" })" }
                 else { "$bus $dtype" }
        $hlth   = if ($d.HealthStatus) { [string]$d.HealthStatus } else { 'Healthy' }
        $szInfo = Format-MarketingDiskSize ([double]$d.Size)
        $rel    = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
        $dTemp  = if ($rel -and $rel.Temperature -gt 0 -and $rel.Temperature -lt 100) { [int]$rel.Temperature } else { $null }
        $dWear  = if ($rel -and $null -ne $rel.Wear -and $rel.Wear -ge 0 -and $rel.Wear -le 100) { [int]$rel.Wear } else { $null }

        $diskList += [pscustomobject]@{
            model      = $name
            type       = $dtype
            interface  = $iface
            size_gb    = $szInfo.gb
            size_gib   = $szInfo.gib
            size_label = $szInfo.label
            health     = $hlth
            temp_c     = $dTemp
            wear_pct   = $dWear
            firmware   = if ($d.FirmwareVersion) { ([string]$d.FirmwareVersion).Trim() } else { $null }
        }
    }
} else {
    $wmiDisks = @(Get-CimInstance Win32_DiskDrive)
    foreach ($d in $wmiDisks) {
        $name  = ([string]$d.Model).Trim()
        $dtype = if ($name -match 'NVMe|SN\d{3}|SSDPEK') { 'NVMe' } elseif ($d.MediaType -match 'SSD' -or $name -match 'SSD') { 'SSD' } else { 'HDD' }
        $hlth  = if ($d.Status -eq 'OK') { 'Healthy' } else { 'Warning' }
        $szInfo = Format-MarketingDiskSize ([double]$d.Size)
        $diskList += [pscustomobject]@{
            model      = $name
            type       = $dtype
            interface  = if ($dtype -eq 'NVMe') { 'PCIe NVMe' } elseif ($dtype -eq 'SSD') { 'SATA SSD' } else { 'SATA HDD' }
            size_gb    = $szInfo.gb
            size_gib   = $szInfo.gib
            size_label = $szInfo.label
            health     = $hlth
            temp_c     = $null
            wear_pct   = $null
            firmware   = $null
        }
    }
}
# Sort NVMe primary first
$diskList = @($diskList | Sort-Object { if ($_.type -eq 'NVMe') { 0 } elseif ($_.type -eq 'SSD') { 1 } else { 2 } })
if (@($diskList | Where-Object { $_.type -in @('NVMe', 'SSD') }).Count -eq 0 -and @($diskList | Where-Object { $_.type -eq 'HDD' }).Count -gt 0) {
    $overallStorageType = 'HDD'
} elseif (@($diskList | Where-Object { $_.type -eq 'NVMe' }).Count -gt 0) {
    $overallStorageType = 'NVMe'
}
if ($diskList | Where-Object { $_.health -notin @('Healthy', 'OK') }) {
    $overallStorageHealth = 'Warning'
}

# 6. Connectivity, True Webcam, Audio & Device Manager
$netAdapters = @(Get-NetAdapter -Physical)
$wifiAdapter = $netAdapters | Where-Object { $_.InterfaceDescription -match 'Wi-Fi|Wireless|802\.11|WLAN|Centrino|Killer' -or $_.Name -match 'Wi-Fi|WLAN' } | Select-Object -First 1
$lanAdapter  = $netAdapters | Where-Object { $_.InterfaceDescription -match 'Ethernet|GbE|LAN|Realtek PCIe|Intel\(R\) Ethernet' -and $_.InterfaceDescription -notmatch 'Bluetooth|Virtual' } | Select-Object -First 1

$pnpAll     = @(Get-PnpDevice)
$btDevices  = @($pnpAll | Where-Object { $_.Class -eq 'Bluetooth' -and $_.Status -eq 'OK' })
$camDevice  = @($pnpAll | Where-Object { ($_.Class -eq 'Camera' -or ($_.Class -eq 'Image' -and $_.FriendlyName -match 'Camera|Webcam|UVC')) -and $_.Status -eq 'OK' }) | Select-Object -First 1
$audDevices = @(Get-CimInstance Win32_SoundDevice | Where-Object { $_.Name -notmatch 'NVIDIA Virtual|Display Audio|Intel\(R\) Display' })
$usbDevices = @($pnpAll | Where-Object { $_.Class -match 'USB' })
$errorDevs  = @($pnpAll | Where-Object { $_.Status -eq 'Error' -and $_.FriendlyName } | Select-Object -ExpandProperty FriendlyName -Unique)

$wifiOk = if ($wifiAdapter) { $wifiAdapter.Status -ne 'Not Present' } else {
    [bool]($pnpAll | Where-Object { $_.Class -eq 'Net' -and $_.FriendlyName -match 'Wi-Fi|Wireless|802\.11|WLAN' -and $_.Status -eq 'OK' })
}
$wifiName = if ($wifiAdapter) { $wifiAdapter.InterfaceDescription.Trim() } else { $null }
$lanName  = if ($lanAdapter)  { $lanAdapter.InterfaceDescription.Trim() }  else { $null }
$btName   = ($btDevices | Where-Object { $_.FriendlyName -match 'Intel|Realtek|MediaTek|Qualcomm|Bluetooth Adapter|Wireless Bluetooth' } | Select-Object -First 1).FriendlyName
$camName  = if ($camDevice)   { $camDevice.FriendlyName.Trim() }           else { $null }
$audName  = if ($audDevices.Count -gt 0) { $audDevices[0].Name.Trim() }    else { $null }
$usbOk    = ($usbDevices.Count -gt 0) -and (@($usbDevices | Where-Object { $_.Status -eq 'Error' }).Count -eq 0)

$dispInfo = Get-DisplayDetails
$batInfo  = Get-BatteryDetails

# Cooling & Thermal: prefer real GPU/SSD sensor over static ACPI dummy zones
$realTemps = @()
if ($null -ne $nvTempC) { $realTemps += $nvTempC }
foreach ($dk in $diskList) { if ($null -ne $dk.temp_c) { $realTemps += $dk.temp_c } }
$maxRealTemp = if ($realTemps.Count -gt 0) { ($realTemps | Measure-Object -Maximum).Maximum } else { $null }
$fanAbnormal = ($null -ne $maxRealTemp -and $maxRealTemp -gt 88)

$uptimeHours   = if ($os.LastBootUpTime) { [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1) } else { $null }
$osInstallDate = if ($os.InstallDate)    { $os.InstallDate.ToString('yyyy-MM-dd') } else { $null }

$report = [ordered]@{
    model                = $fullModel
    manufacturer         = if ($cs.Manufacturer) { $cs.Manufacturer.Trim() } else { 'Unknown' }
    serial               = if ($bios.SerialNumber) { $bios.SerialNumber.Trim() } else { $null }
    motherboard          = $boardStr
    bios                 = $biosVer
    os                   = if ($os.Caption) { "$($os.Caption.Trim()) (Build $($os.BuildNumber))" } else { 'Windows' }
    os_arch              = $os.OSArchitecture
    os_install_date      = $osInstallDate
    cpu                  = if ($cpu.Name) { $cpu.Name.Trim() } else { 'Unknown CPU' }
    cpu_cores            = if ($cpu.NumberOfCores) { [int]$cpu.NumberOfCores } else { $null }
    cpu_threads          = if ($cpu.NumberOfLogicalProcessors) { [int]$cpu.NumberOfLogicalProcessors } else { $null }
    cpu_max_ghz          = $cpuMaxGhz
    cpu_l2_mb            = $cpuL2Mb
    cpu_l3_mb            = $cpuL3Mb
    gpu                  = $primaryGpu
    gpus                 = $gpuList
    display              = $dispInfo
    ram_gb               = $ramGb
    ram_type             = $ramType
    ram_form_factor      = $ramFormFactor
    ram_channel          = $ramChannel
    ram_speed            = $ramSpeed
    ram_voltage          = $ramVoltage
    ram_slots_used       = $ramSticks.Count
    ram_slots_total      = $totalSlots
    ram_modules          = $ramModules
    storage_type         = $overallStorageType
    storage_health       = $overallStorageHealth
    disks                = $diskList
    battery_present      = $batInfo.present
    battery_model        = $batInfo.model
    battery_manufacturer = $batInfo.manufacturer
    battery_chemistry    = $batInfo.chemistry
    battery_health       = $batInfo.health
    battery_wear_pct     = $batInfo.wear_pct
    battery_design_wh    = $batInfo.design_wh
    battery_full_wh      = $batInfo.full_wh
    battery_design_mwh   = $batInfo.design_mwh
    battery_full_mwh     = $batInfo.full_mwh
    battery_cycles       = $batInfo.cycles
    battery_charge_pct   = $batInfo.charge_pct
    battery_charging_str = $batInfo.charging_state
    battery_is_charging  = $batInfo.is_charging
    battery_condition    = $batInfo.condition
    wifi                 = [bool]$wifiOk
    wifi_name            = $wifiName
    wifi_connected       = [bool]($wifiAdapter -and $wifiAdapter.Status -eq 'Up')
    bluetooth            = ($btDevices.Count -gt 0)
    bluetooth_name       = $btName
    lan                  = if ($lanAdapter) { $true } else { $null }
    lan_name             = $lanName
    webcam_name          = $camName
    audio_name           = $audName
    usb_ok               = [bool]$usbOk
    pnp_errors           = $errorDevs
    fan_detected         = ($realTemps.Count -gt 0)
    fan_abnormal         = [bool]$fanAbnormal
    max_temp_c           = $maxRealTemp
    uptime_hours         = $uptimeHours
    timestamp            = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    agent                = 'ZanCheck-Windows v3.1'
}

$json = $report | ConvertTo-Json -Depth 7
Set-Clipboard -Value $json -ErrorAction SilentlyContinue

if ($ZanSyncUrl) {
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $null = Invoke-RestMethod -Method Post -Uri $ZanSyncUrl -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 15
        Write-Host ""
        Write-Host "  [AUTO-SYNC SUKSES] Spesifikasi lengkap terkirim ke browser ZanCheck!" -ForegroundColor Green
        Write-Host "  Silakan kembali ke tab browser lo." -ForegroundColor Cyan
        Start-Sleep -Seconds 1
    } catch {
        Write-Host ""
        Write-Host "  [INFO] Data sudah disalin otomatis ke Clipboard!" -ForegroundColor Yellow
        Write-Host "  Tinggal klik 'Tempel Clipboard' di web ZanCheck." -ForegroundColor Yellow
        Start-Sleep -Seconds 3
    }
} else {
    $outDir  = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $outFile = Join-Path $outDir 'zancheck-report.json'
    [System.IO.File]::WriteAllText($outFile, $json, [System.Text.UTF8Encoding]::new($false))
    Write-Host ""
    Write-Host "  [OK] Laporan lengkap disalin ke Clipboard & disimpan di: $outFile" -ForegroundColor Green
    Write-Host ""
    Write-Host $json
}
