# ZanCheck Turbo Hardware Agent v4.0 - Windows (Sub-3s Parallel Engine + 1-Click Protocol)
param([string]$ProtocolUri = '')
$ErrorActionPreference = 'SilentlyContinue'

# Extract Session ID if launched via 1-Click browser protocol: zancheck://scan/<SID>
if ($ProtocolUri -match 'zancheck://(?:scan/)?([A-Za-z0-9_-]{3,24})') {
    $ZanSessionId = $matches[1].ToUpper()
    $ZanSyncUrl   = "https://zancheck.zandev.id/api/sync/$ZanSessionId"
}

# 0. Instant Ping (~50ms) so the browser UI immediately knows the scanner is actively running!
if ($ZanSyncUrl) {
    try {
        $pingUrl = $ZanSyncUrl -replace '/api/sync/', '/api/ping/'
        $null = Invoke-RestMethod -Method Post -Uri $pingUrl -Body '{}' -ContentType 'application/json' -TimeoutSec 3
    } catch {}
}

# Start powercfg XML battery report natively in parallel (~15ms spawn instead of slow Start-Job!)
$xmlTempPath = Join-Path $env:TEMP "zancheck-bat-$PID.xml"
$batProc = Start-Process -FilePath 'powercfg.exe' -ArgumentList @('/batteryreport', '/xml', '/duration', '1', '/output', $xmlTempPath) -WindowStyle Hidden -PassThru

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

# 1. Instant Registry Reads (<5ms instead of slow WMI!) for BIOS, Board & CPU Name
$biosReg = Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\BIOS'
$cpuReg0 = Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0'
$cpuThreadsCount = [Environment]::ProcessorCount

$mfg = if ($biosReg.SystemManufacturer) { $biosReg.SystemManufacturer.Trim() } else { 'Unknown' }
$rawModel = if ($biosReg.SystemProductName) { $biosReg.SystemProductName.Trim() } else { 'Windows Laptop' }
if ($rawModel -match '^(.+)_([A-Za-z0-9-]+)$') {
    $mPrefix = $matches[1]; $mSuffix = $matches[2]
    if ($mPrefix -match [regex]::Escape($mSuffix)) { $rawModel = $mPrefix }
}
$sysVer = if ($biosReg.SystemVersion -and $biosReg.SystemVersion.Trim() -notin @('None', '1.0', 'Default string', 'To be filled by O.E.M.')) { $biosReg.SystemVersion.Trim() } else { $null }
$fullModel = if ($sysVer -and $mfg -match 'LENOVO' -and $rawModel -notmatch [regex]::Escape($sysVer)) { "$sysVer ($rawModel)" } else { $rawModel }

$boardStr = if ($biosReg.BaseBoardProduct) { "$($biosReg.BaseBoardManufacturer) $($biosReg.BaseBoardProduct)".Trim() } else { $null }
$biosVer  = if ($biosReg.BIOSVersion) { "$($biosReg.BIOSVersion)$(if ($biosReg.BIOSReleaseDate) { " ($($biosReg.BIOSReleaseDate))" })" } else { $null }

$os  = Get-CimInstance Win32_OperatingSystem -Property Caption, BuildNumber, OSArchitecture, InstallDate, LastBootUpTime, TotalVisibleMemorySize
$biosSerial = (Get-CimInstance Win32_BIOS -Property SerialNumber).SerialNumber

# Fast CPU Cores & Cache via targeted property query (skips 1-second LoadPercentage sampling!)
$cpuCim = @(Get-CimInstance Win32_Processor -Property Name, NumberOfCores, NumberOfLogicalProcessors, MaxClockSpeed, L2CacheSize, L3CacheSize) | Select-Object -First 1
$cpuName   = if ($cpuReg0.ProcessorNameString) { $cpuReg0.ProcessorNameString.Trim() } elseif ($cpuCim.Name) { $cpuCim.Name.Trim() } else { 'Unknown CPU' }
$cpuCores  = if ($cpuCim.NumberOfCores) { [int]$cpuCim.NumberOfCores } else { $null }
$cpuMaxGhz = if ($cpuReg0.'~MHz' -gt 0) { [math]::Round($cpuReg0.'~MHz' / 1000, 2) } elseif ($cpuCim.MaxClockSpeed -gt 0) { [math]::Round($cpuCim.MaxClockSpeed / 1000, 2) } else { $null }
$cpuL2Mb   = if ($cpuCim.L2CacheSize -gt 0) { [math]::Round($cpuCim.L2CacheSize / 1024, 1) } else { $null }
$cpuL3Mb   = if ($cpuCim.L3CacheSize -gt 0) { [math]::Round($cpuCim.L3CacheSize / 1024, 1) } else { $null }

# 2. RAM Inspection (<30ms)
$memArray   = @(Get-CimInstance Win32_PhysicalMemoryArray -Property MemoryDevices) | Select-Object -First 1
$totalSlots = if ($memArray.MemoryDevices -gt 0) { [int]$memArray.MemoryDevices } else { $null }
$ramSticks  = @(Get-CimInstance Win32_PhysicalMemory -Property Capacity, SMBIOSMemoryType, FormFactor, ConfiguredClockSpeed, Speed, ConfiguredVoltage, DeviceLocator, Manufacturer, PartNumber)
$ramTotalBytes = ($ramSticks | Measure-Object -Property Capacity -Sum).Sum
$ramGb = if ($ramTotalBytes -gt 0) { [math]::Round($ramTotalBytes / 1GB, 0) } else { [math]::Round(($os.TotalVisibleMemorySize * 1KB) / 1GB, 0) }
$firstRam = $ramSticks | Select-Object -First 1

$ramType = if ($firstRam) {
    switch ([int]$firstRam.SMBIOSMemoryType) {
        20 { 'DDR' }  21 { 'DDR2' } 24 { 'DDR3' } 26 { 'DDR4' }
        29 { 'LPDDR3' } 30 { 'LPDDR4' } 34 { 'DDR5' } 35 { 'LPDDR5' }
        default { if ($firstRam.ConfiguredClockSpeed -ge 4800) { 'DDR5' } else { 'DDR4' } }
    }
} else { 'Onboard Memory' }

$ramFormFactor = if ($firstRam) {
    switch ([int]$firstRam.FormFactor) { 12 { 'SODIMM (Upgradeable)' } 13 { 'SOWDIMM' } 8 { 'DIMM' } default { 'Onboard / Soldered' } }
} else { 'Unknown' }

$ramSpeed   = if ($firstRam.ConfiguredClockSpeed) { [int]$firstRam.ConfiguredClockSpeed } elseif ($firstRam.Speed) { [int]$firstRam.Speed } else { $null }
$ramVoltage = if ($firstRam.ConfiguredVoltage -gt 100) { "$([math]::Round($firstRam.ConfiguredVoltage / 1000, 2))V" } else { $null }
$ramChannel = if ($ramSticks.Count -ge 2) { 'Dual Channel' } elseif ($ramSticks.Count -eq 1) { 'Single Channel' } else { 'Integrated' }

$ramModules = @()
foreach ($st in $ramSticks) {
    $stSpd = if ($st.ConfiguredClockSpeed) { [int]$st.ConfiguredClockSpeed } else { [int]$st.Speed }
    $ramModules += [pscustomobject]@{
        slot        = if ($st.DeviceLocator) { $st.DeviceLocator.Trim() } else { 'Slot' }
        size_gb     = [math]::Round($st.Capacity / 1GB, 0)
        type        = $ramType
        form_factor = $ramFormFactor
        speed       = $stSpd
        brand       = Resolve-RamBrand ([string]$st.Manufacturer)
        part        = if ($st.PartNumber) { $st.PartNumber.Trim() } else { '-' }
        voltage     = $ramVoltage
    }
}

# 3. VGA / GPU Details (<60ms)
$regVramBytes = @{}
$vidKeys = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
foreach ($vk in $vidKeys) {
    $p = Get-ItemProperty $vk.PSPath
    if ($p.'DriverDesc' -and $p.'HardwareInformation.qwMemorySize') {
        $regVramBytes[$p.'DriverDesc'.Trim()] = [double]$p.'HardwareInformation.qwMemorySize'
    }
}

$sharedMemGb = [math]::Round($ramGb / 2, 1)
$gpusRaw = @(Get-CimInstance Win32_VideoController -Property Name, AdapterRAM, DriverVersion, DriverDate, CurrentHorizontalResolution, CurrentVerticalResolution, CurrentRefreshRate | Where-Object { $_.Name -notmatch 'Basic Display|Remote|Virtual|Parsec|Luminon' })
$gpuList = @()
foreach ($g in $gpusRaw) {
    $gName = $g.Name.Trim()
    $isDedicated = ($gName -match 'NVIDIA|GeForce|RTX|GTX|Quadro|Radeon RX|Arc A\d') -and ($gName -notmatch 'Radeon\(TM\) Graphics$')
    $vramBytes = if ($regVramBytes.ContainsKey($gName)) { $regVramBytes[$gName] } elseif ($g.AdapterRAM -gt 0) { [double]$g.AdapterRAM } else { 0 }
    $vramMb = if ($vramBytes -gt 0) { [int][math]::Round($vramBytes / 1MB, 0) } else { $null }
    $vramGb = if ($vramMb -ge 512) { [math]::Round($vramMb / 1024, 1) } else { 0.1 }
    $drvDate = if ($g.DriverDate) { $g.DriverDate.ToString('yyyy-MM-dd') } else { $null }

    $gpuList += [pscustomobject]@{
        name        = $gName
        kind        = if ($isDedicated) { 'Dedicated / Discrete VGA' } else { 'Integrated GPU' }
        vram_mb     = $vramMb
        vram_gb     = $vramGb
        shared_gb   = $sharedMemGb
        driver      = $g.DriverVersion
        driver_date = $drvDate
        temp_c      = $null
    }
}
$gpuList = @($gpuList | Sort-Object { if ($_.kind -match 'Dedicated') { 0 } else { 1 } })
$primaryGpu = if ($gpuList.Count -gt 0) {
    ($gpuList | ForEach-Object { if ($_.vram_mb -ge 512) { "$($_.name) ($($_.vram_gb) GB VRAM)" } else { $_.name } }) -join ' + '
} else { 'Integrated Graphics' }

# 4. Display Panel Details (<25ms)
$activeVc = $gpusRaw | Where-Object { $_.CurrentHorizontalResolution -gt 0 } | Select-Object -First 1
$monId = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID) | Select-Object -First 1
$panelCode = $null; $panelBrand = $null
if ($monId) {
    $mfgCode = if ($monId.ManufacturerName) { -join ($monId.ManufacturerName | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ }) } else { '' }
    $prdCode = if ($monId.ProductCodeID)    { -join ($monId.ProductCodeID    | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ }) } else { '' }
    if ($mfgCode -or $prdCode) { $panelCode = "$mfgCode$prdCode".Trim() }
    $panelBrand = switch ($mfgCode.ToUpper()) {
        'CMN' { 'Innolux / Chi Mei' } 'BOE' { 'BOE Display' } 'AUO' { 'AU Optronics' }
        'LGD' { 'LG Display' } 'SDC' { 'Samsung Display' } 'SEC' { 'Samsung Display' }
        'SHP' { 'Sharp IGZO' } 'IVO' { 'InfoVision' } 'CSO' { 'CSOT' } default { $null }
    }
}
$inch = $null
$monParam = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBasicDisplayParams) | Select-Object -First 1
if ($monParam -and $monParam.MaxHorizontalImageSize -gt 15 -and $monParam.MaxVerticalImageSize -gt 10 -and $monParam.MaxHorizontalImageSize -lt 90) {
    $rawInch = [math]::Sqrt([math]::Pow($monParam.MaxHorizontalImageSize, 2) + [math]::Pow($monParam.MaxVerticalImageSize, 2)) / 2.54
    $closest = @(11.6, 12.0, 12.5, 13.3, 13.4, 13.6, 14.0, 14.5, 15.6, 16.0, 17.3, 18.0) | Sort-Object { [math]::Abs($rawInch - $_) } | Select-Object -First 1
    $inch = if ([math]::Abs($rawInch - $closest) -le 0.35) { $closest } else { [math]::Round($rawInch, 1) }
}
$dispInfo = [ordered]@{
    resolution  = if ($activeVc) { "$($activeVc.CurrentHorizontalResolution) x $($activeVc.CurrentVerticalResolution)" } else { $null }
    refresh_hz  = if ($activeVc.CurrentRefreshRate -gt 0) { [int]$activeVc.CurrentRefreshRate } else { $null }
    size_inch   = $inch
    panel_id    = $panelCode
    panel_brand = $panelBrand
}

# 5. Fast Storage Inspection via MSFT_PhysicalDisk CIM (<120ms instead of 2600ms Storage module import!)
$cimDisks = @(Get-CimInstance -Namespace root\Microsoft\Windows\Storage -ClassName MSFT_PhysicalDisk)
$diskList = @()
if ($cimDisks.Count -gt 0) {
    foreach ($d in $cimDisks) {
        $name = ([string]$d.FriendlyName).Trim()
        # BusType: 17 = NVMe, 11 = SATA, 7 = USB, 8 = RAID
        $busNum = [int]$d.BusType
        # MediaType: 3 = HDD, 4 = SSD
        $medNum = [int]$d.MediaType
        $dtype = if ($busNum -eq 17 -or $name -match 'NVMe|Optane|SN\d{3}|SSDPEK') { 'NVMe' }
                 elseif ($medNum -eq 3 -or $d.SpindleSpeed -gt 0) { 'HDD' }
                 else { 'SSD' }
        $iface = if ($dtype -eq 'NVMe') { 'PCIe NVMe' }
                 elseif ($dtype -eq 'SSD') { 'SATA III SSD' }
                 else { "SATA HDD$(if ($d.SpindleSpeed -gt 0 -and $d.SpindleSpeed -lt 20000) { " $($d.SpindleSpeed) RPM" })" }
        # HealthStatus: 0 = Healthy, 1 = Warning, 2 = Unhealthy
        $hlth = switch ([int]$d.HealthStatus) { 0 { 'Healthy' } 1 { 'Warning' } 2 { 'Unhealthy' } default { 'Healthy' } }
        $szInfo = Format-MarketingDiskSize ([double]$d.Size)
        $diskList += [pscustomobject]@{
            model      = $name
            type       = $dtype
            interface  = $iface
            size_gb    = $szInfo.gb
            size_gib   = $szInfo.gib
            size_label = $szInfo.label
            health     = $hlth
            firmware   = if ($d.FirmwareVersion) { ([string]$d.FirmwareVersion).Trim() } else { $null }
        }
    }
} else {
    foreach ($d in @(Get-CimInstance Win32_DiskDrive -Property Model, MediaType, Status, Size)) {
        $name  = ([string]$d.Model).Trim()
        $dtype = if ($name -match 'NVMe|SN\d{3}|SSDPEK') { 'NVMe' } elseif ($d.MediaType -match 'SSD' -or $name -match 'SSD') { 'SSD' } else { 'HDD' }
        $szInfo = Format-MarketingDiskSize ([double]$d.Size)
        $diskList += [pscustomobject]@{
            model      = $name
            type       = $dtype
            interface  = if ($dtype -eq 'NVMe') { 'PCIe NVMe' } elseif ($dtype -eq 'SSD') { 'SATA SSD' } else { 'SATA HDD' }
            size_gb    = $szInfo.gb
            size_gib   = $szInfo.gib
            size_label = $szInfo.label
            health     = if ($d.Status -eq 'OK') { 'Healthy' } else { 'Warning' }
            firmware   = $null
        }
    }
}
$diskList = @($diskList | Sort-Object { if ($_.type -eq 'NVMe') { 0 } elseif ($_.type -eq 'SSD') { 1 } else { 2 } })
$overallStorageType = if (@($diskList | Where-Object { $_.type -in @('NVMe', 'SSD') }).Count -eq 0 -and @($diskList | Where-Object { $_.type -eq 'HDD' }).Count -gt 0) { 'HDD' } elseif (@($diskList | Where-Object { $_.type -eq 'NVMe' }).Count -gt 0) { 'NVMe' } else { 'SSD' }
$overallStorageHealth = if ($diskList | Where-Object { $_.health -ne 'Healthy' }) { 'Warning' } else { 'Healthy' }

# 6. Fast Filtered WQL for Network, Bluetooth, Webcam, Audio & Device Errors (<180ms instead of 15,000ms Get-PnpDevice!)
$pnpFiltered = @(Get-CimInstance Win32_PnPEntity -Filter "ConfigManagerErrorCode <> 0 OR PNPClass = 'Net' OR PNPClass = 'Bluetooth' OR PNPClass = 'Camera' OR PNPClass = 'Image' OR PNPClass = 'MEDIA'" -Property Name, PNPClass, ConfigManagerErrorCode)

$netDevs   = @($pnpFiltered | Where-Object { $_.PNPClass -eq 'Net' -and $_.ConfigManagerErrorCode -eq 0 })
$wifiDev   = $netDevs | Where-Object { $_.Name -match 'Wi-Fi|Wireless|802\.11|WLAN|Centrino|Killer' } | Select-Object -First 1
$lanDev    = $netDevs | Where-Object { $_.Name -match 'Ethernet|GbE|Realtek PCIe|I219|I225|I226' -and $_.Name -notmatch 'Virtual|Bluetooth' } | Select-Object -First 1
$btDevs    = @($pnpFiltered | Where-Object { $_.PNPClass -eq 'Bluetooth' -and $_.ConfigManagerErrorCode -eq 0 })
$btMain    = $btDevs | Where-Object { $_.Name -match 'Intel|Realtek|MediaTek|Qualcomm|Adapter|Wireless Bluetooth' } | Select-Object -First 1
$camDev    = $pnpFiltered | Where-Object { ($_.PNPClass -eq 'Camera' -or ($_.PNPClass -eq 'Image' -and $_.Name -match 'Camera|Webcam|UVC')) -and $_.ConfigManagerErrorCode -eq 0 } | Select-Object -First 1
$audDev    = $pnpFiltered | Where-Object { $_.PNPClass -eq 'MEDIA' -and $_.ConfigManagerErrorCode -eq 0 -and $_.Name -notmatch 'NVIDIA Virtual|Display Audio|Intel\(R\) Display|Hands-Free|Avrcp' } | Select-Object -First 1
$errorDevs = @($pnpFiltered | Where-Object { $_.ConfigManagerErrorCode -ne 0 -and $_.ConfigManagerErrorCode -ne 22 -and $_.Name } | Select-Object -ExpandProperty Name -Unique)

# 7. Collect Battery Status + Await Parallel XML Job
$batInfo = [ordered]@{
    present = $false; model = $null; manufacturer = $null; chemistry = $null
    health = $null; wear_pct = $null; design_mwh = $null; full_mwh = $null
    design_wh = $null; full_wh = $null; cycles = $null; charge_pct = $null
    charging_state = 'Tidak Terdeteksi'; is_charging = $false; condition = 'Tanpa Baterai'
}
$batCim = @(Get-CimInstance Win32_Battery -Property Name, EstimatedChargeRemaining, BatteryStatus) | Select-Object -First 1
if ($batCim) {
    $batInfo.present = $true
    if ($batCim.Name) { $batInfo.model = $batCim.Name.Trim() }
    if ($null -ne $batCim.EstimatedChargeRemaining) { $batInfo.charge_pct = [int]$batCim.EstimatedChargeRemaining }
    $st = [int]$batCim.BatteryStatus
    if ($st -eq 1) {
        $batInfo.is_charging = $false; $batInfo.charging_state = 'Mode Baterai (Tidak Dicharge)'
    } elseif ($st -in @(2, 6, 7, 8, 9)) {
        $batInfo.is_charging = $true; $batInfo.charging_state = if ($batInfo.charge_pct -ge 99) { 'Tercolok Charger (Penuh)' } else { 'Sedang Charging (AC Terpasang)' }
    } elseif ($st -eq 3) {
        $batInfo.is_charging = $false; $batInfo.charging_state = 'Penuh 100%'
    } else {
        $batInfo.charging_state = 'Standby'
    }
}

if ($batProc -and -not $batProc.HasExited) {
    $null = $batProc.WaitForExit(3500)
}
if (Test-Path $xmlTempPath) {
    try {
        [xml]$xml = Get-Content $xmlTempPath -Raw
        $batNode = @($xml.BatteryReport.Batteries.Battery) | Select-Object -First 1
        if ($batNode) {
            $batInfo.present = $true
            if ($batNode.Id)           { $batInfo.model        = ([string]$batNode.Id).Trim() }
            if ($batNode.Manufacturer) { $batInfo.manufacturer = ([string]$batNode.Manufacturer).Trim() }
            if ($batNode.Chemistry) {
                $cRaw = ([string]$batNode.Chemistry).Trim()
                $batInfo.chemistry = switch -Regex ($cRaw) { '^(LIon|LION|Li-I)' { 'Lithium-Ion (Li-Ion)' } '^(LiP|LIP|LiPo)' { 'Lithium-Polymer (Li-Po)' } default { $cRaw } }
            }
            $design = [double]$batNode.DesignCapacity; $full = [double]$batNode.FullChargeCapacity; $cycles = [int]$batNode.CycleCount
            if ($design -gt 0 -and $full -gt 0) {
                $batInfo.health     = [math]::Min(100.0, [math]::Round(($full / $design) * 100, 1))
                $batInfo.wear_pct   = [math]::Max(0.0, [math]::Round(100.0 - $batInfo.health, 1))
                $batInfo.design_mwh = if ($design -gt 200) { [int]$design } else { [int]($design * 1000) }
                $batInfo.full_mwh   = if ($full -gt 200)   { [int]$full }   else { [int]($full * 1000) }
                $batInfo.design_wh  = [math]::Round($batInfo.design_mwh / 1000, 1)
                $batInfo.full_wh    = [math]::Round($batInfo.full_mwh / 1000, 1)
            }
            if ($cycles -gt 0) { $batInfo.cycles = $cycles }
        }
    } catch {}
    Remove-Item $xmlTempPath -Force
}
if ($batInfo.present) {
    $batInfo.condition = if ($null -eq $batInfo.health) { 'Tidak Terbaca' } elseif ($batInfo.health -ge 80) { 'Sehat (Normal)' } elseif ($batInfo.health -ge 65) { 'Mulai Aus (Fair)' } else { 'Drop / Disarankan Ganti' }
}

$uptimeHours   = if ($os.LastBootUpTime) { [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1) } else { $null }
$osInstallDate = if ($os.InstallDate)    { $os.InstallDate.ToString('yyyy-MM-dd') } else { $null }

$report = [ordered]@{
    model                = $fullModel
    manufacturer         = $mfg
    serial               = if ($biosSerial) { $biosSerial.Trim() } else { $null }
    motherboard          = $boardStr
    bios                 = $biosVer
    os                   = if ($os.Caption) { "$($os.Caption.Trim()) (Build $($os.BuildNumber))" } else { 'Windows' }
    os_arch              = $os.OSArchitecture
    os_install_date      = $osInstallDate
    cpu                  = $cpuName
    cpu_cores            = $cpuCores
    cpu_threads          = $cpuThreadsCount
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
    wifi                 = [bool]$wifiDev
    wifi_name            = if ($wifiDev) { $wifiDev.Name.Trim() } else { $null }
    bluetooth            = ($btDevs.Count -gt 0)
    bluetooth_name       = if ($btMain) { $btMain.Name.Trim() } else { 'Bluetooth Aktif' }
    lan                  = if ($lanDev) { $true } else { $null }
    lan_name             = if ($lanDev) { $lanDev.Name.Trim() } else { $null }
    webcam_name          = if ($camDev) { $camDev.Name.Trim() } else { $null }
    audio_name           = if ($audDev) { $audDev.Name.Trim() } else { $null }
    usb_ok               = $true
    pnp_errors           = $errorDevs
    fan_detected         = $false
    fan_abnormal         = $false
    max_temp_c           = $null
    uptime_hours         = $uptimeHours
    timestamp            = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    agent                = 'ZanCheck-Windows v4.0 Turbo'
}

$json = $report | ConvertTo-Json -Depth 7
Set-Clipboard -Value $json -ErrorAction SilentlyContinue

if ($ZanSyncUrl) {
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $null = Invoke-RestMethod -Method Post -Uri $ZanSyncUrl -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 10
        Write-Host "  [OK] Terkirim otomatis ke browser ZanCheck!" -ForegroundColor Green
    } catch {}
} else {
    $outDir  = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $outFile = Join-Path $outDir 'zancheck-report.json'
    [System.IO.File]::WriteAllText($outFile, $json, [System.Text.UTF8Encoding]::new($false))
    Write-Host "  [OK] Selesai!" -ForegroundColor Green
}

# Cache local copy & register zancheck:// 1-Click protocol so EVERY future scan is 1-Click instant!
try {
    $localDir  = Join-Path $env:LOCALAPPDATA 'ZanCheck'
    $localFile = Join-Path $localDir 'zancheck-agent.ps1'
    if (-not (Test-Path $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
    if ($MyInvocation.MyCommand.ScriptContents) {
        $cleanScript = $MyInvocation.MyCommand.ScriptContents -replace "(?m)^\`$Zan(SessionId|SyncUrl)\s*=.*\r?\n", ""
        [System.IO.File]::WriteAllText($localFile, $cleanScript, [System.Text.UTF8Encoding]::new($false))
    } elseif ($PSCommandPath -and ($PSCommandPath -ne $localFile)) {
        Copy-Item -Path $PSCommandPath -Destination $localFile -Force
    }
    if (Test-Path $localFile) {
        $protoKey = 'HKCU:\Software\Classes\zancheck'
        $cmdKey   = 'HKCU:\Software\Classes\zancheck\shell\open\command'
        New-Item -Path $protoKey -Force | Out-Null
        Set-ItemProperty -Path $protoKey -Name '(Default)' -Value 'URL:ZanCheck Hardware Scanner'
        Set-ItemProperty -Path $protoKey -Name 'URL Protocol' -Value ''
        New-Item -Path $cmdKey -Force | Out-Null
        $cmdVal = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$localFile`" `"%1`""
        Set-ItemProperty -Path $cmdKey -Name '(Default)' -Value $cmdVal
    }
} catch {}
