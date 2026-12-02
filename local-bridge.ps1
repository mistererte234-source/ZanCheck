# ZanCheck Localhost Bridge v5.0 (127.0.0.1:18791)
# Non-admin loopback HTTP bridge with W3C Private Network Access (PNA) CORS support.
$ErrorActionPreference = 'SilentlyContinue'

$Port = 18791
$AgentPath = Join-Path $PSScriptRoot 'agent-windows.ps1'

function Get-HardwareReportJson([bool]$ForceFull = $false) {
    if (-not $script:CachedBaseReport -or $ForceFull) {
        $out = & $AgentPath -SilentMode
        if ($out) {
            $script:CachedBaseReport = $out | ConvertFrom-Json
        }
    }
    if ($script:CachedBaseReport) {
        # Always refresh live battery charge % & AC charging status in <40ms!
        $batCim = @(Get-CimInstance Win32_Battery -Property EstimatedChargeRemaining, BatteryStatus) | Select-Object -First 1
        if ($batCim) {
            if ($null -ne $batCim.EstimatedChargeRemaining) {
                $script:CachedBaseReport.battery_charge_pct = [int]$batCim.EstimatedChargeRemaining
            }
            $st = [int]$batCim.BatteryStatus
            if ($st -eq 1) {
                $script:CachedBaseReport.battery_is_charging    = $false
                $script:CachedBaseReport.battery_charging_str   = 'Mode Baterai (Tidak Dicharge)'
            } elseif ($st -in @(2, 6, 7, 8, 9)) {
                $script:CachedBaseReport.battery_is_charging    = $true
                $script:CachedBaseReport.battery_charging_str   = if ($script:CachedBaseReport.battery_charge_pct -ge 99) { 'Tercolok Charger (Penuh)' } else { 'Sedang Charging (AC Terpasang)' }
            } elseif ($st -eq 3) {
                $script:CachedBaseReport.battery_is_charging    = $false
                $script:CachedBaseReport.battery_charging_str   = 'Penuh 100%'
            }
        }
        $script:CachedBaseReport.timestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        return ($script:CachedBaseReport | ConvertTo-Json -Depth 7)
    }
    return '{"error":"scan_failed"}'
}

# Pre-warm hardware cache on startup (~2.5s) so 1-click web scans respond in <100ms!
Write-Host "  [ZanCheck Bridge] Memuat profil hardware awal..." -ForegroundColor Cyan
$null = Get-HardwareReportJson -ForceFull $true

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
try {
    $listener.Start()
} catch {
    Write-Host "  [ZanCheck Bridge] Port $Port sudah aktif dijalankan instance lain." -ForegroundColor Yellow
    exit 0
}

Write-Host "  [ZanCheck Bridge] Aktif di http://127.0.0.1:$Port (Siap menerima 1-Klik Scan dari Browser!)" -ForegroundColor Green

while ($true) {
    try {
        $client = $listener.AcceptTcpClient()
        $client.ReceiveTimeout = 3000
        $client.SendTimeout    = 5000
        $stream = $client.GetStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 4096, $true)

        $reqLine = $reader.ReadLine()
        if (-not $reqLine) { $client.Close(); continue }

        $parts  = $reqLine -split ' '
        $method = $parts[0].ToUpper()
        $path   = if ($parts.Count -gt 1) { $parts[1] } else { '/' }

        $origin = '*'
        while ($true) {
            $hdr = $reader.ReadLine()
            if ([string]::IsNullOrEmpty($hdr)) { break }
            if ($hdr -match '^Origin:\s*(.+)$') { $origin = $matches[1].Trim() }
        }

        if ($method -eq 'OPTIONS') {
            $respHeaders = @(
                'HTTP/1.1 204 No Content',
                "Access-Control-Allow-Origin: $origin",
                'Vary: Origin',
                'Access-Control-Allow-Methods: GET, OPTIONS',
                'Access-Control-Allow-Headers: Content-Type',
                'Access-Control-Allow-Private-Network: true',
                'Access-Control-Max-Age: 86400',
                'Content-Length: 0',
                'Connection: close',
                '', ''
            ) -join "`r`n"
            $hBytes = [System.Text.Encoding]::ASCII.GetBytes($respHeaders)
            $stream.Write($hBytes, 0, $hBytes.Length)
            $client.Close()
            continue
        }

        $bodyJson = if ($path -match '^/ping') {
            '{"ok":true,"bridge":"ZanCheck Local Bridge v5.0"}'
        } elseif ($path -match '^/scan') {
            $force = ($path -match 'fresh=1')
            Get-HardwareReportJson -ForceFull $force
        } else {
            '{"status":"running"}'
        }

        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyJson)
        $respHeaders = @(
            'HTTP/1.1 200 OK',
            'Content-Type: application/json; charset=utf-8',
            "Access-Control-Allow-Origin: $origin",
            'Vary: Origin',
            'Access-Control-Allow-Methods: GET, OPTIONS',
            'Access-Control-Allow-Private-Network: true',
            'Cache-Control: no-store, no-cache, must-revalidate',
            "Content-Length: $($bodyBytes.Length)",
            'Connection: close',
            '', ''
        ) -join "`r`n"

        $hBytes = [System.Text.Encoding]::ASCII.GetBytes($respHeaders)
        $stream.Write($hBytes, 0, $hBytes.Length)
        $stream.Write($bodyBytes, 0, $bodyBytes.Length)
        $stream.Flush()
        $client.Close()
    } catch {
        try { if ($client) { $client.Close() } } catch {}
    }
}
