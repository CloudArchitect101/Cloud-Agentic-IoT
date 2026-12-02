# Sends a provisioning bundle to an ESP32. (Windows)
#
# Usage: .\scripts\provision-device.ps1 -Bundle .\bundle.json -Port COM5
#
# Like provision-device.sh, it first erases the board's NVS partition: the
# identity, certificate, private key, Wi-Fi networks and settings it held
# before. The firmware keeps the first identity it gets, so without this a
# reused board, or one moving to a new AWS account, would refuse the bundle.
# Only NVS is erased, at the place the board's own partition table gives,
# never the whole flash: the firmware stays. esptool is the one arduino-cli
# installed with the ESP32 core; -Esptool or $env:ESPTOOL overrides it.
#
# NOT SAFE YET: unlike provision-device.sh, this still sends the bundle in one
# burst and does not wait for the board to ask for it. If the board is asking
# when the burst arrives, it can lose characters from inside the certificate
# or key and still store the result, once. Provision from macOS or Linux with
# provision-device.sh until this waits and paces the same way, and keep the
# bundle until the board says "aws: connected".
param(
    [Parameter(Mandatory=$true)][string]$Bundle,
    [Parameter(Mandatory=$true)][string]$Port,
    [string]$Esptool = $env:ESPTOOL
)
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $Bundle)) { throw "Bundle not found: $Bundle" }

# 1. The bundle first: nothing is erased for a bundle the board cannot use.
$json = Get-Content $Bundle -Raw | ConvertFrom-Json
foreach ($field in 'thingName', 'endpoint', 'ssid', 'certificatePem', 'privateKey') {
    if (-not $json.$field) { throw "$Bundle has no $field. Nothing was erased or sent." }
}
if ($json.privateKey -notmatch 'PRIVATE KEY-----') { throw "$Bundle's privateKey is not a PEM private key. Nothing was erased or sent." }
$payload = $json | Select-Object ssid, passphrase, thingName, endpoint, certificatePem, privateKey |
    ConvertTo-Json -Compress -Depth 10

Write-Host "Thing: $($json.thingName)"
Write-Host "Port:  $Port"

# 2. Find esptool.
if (-not $Esptool) {
    $root = Join-Path $env:LOCALAPPDATA 'Arduino15\packages\esp32\tools\esptool_py'
    $newest = Get-ChildItem $root -Directory -ErrorAction SilentlyContinue |
        Sort-Object { try { [version]($_.Name -replace '[^0-9.].*$', '') } catch { [version]'0.0' } } |
        Select-Object -Last 1
    if ($newest -and (Test-Path (Join-Path $newest.FullName 'esptool.exe'))) {
        $Esptool = Join-Path $newest.FullName 'esptool.exe'
    } elseif (Get-Command esptool -ErrorAction SilentlyContinue) {
        $Esptool = (Get-Command esptool).Source
    } else {
        throw 'esptool not found. It comes with the ESP32 core: run arduino-cli core install esp32:esp32 (or pass -Esptool). Nothing was erased or sent.'
    }
}
# esptool 5 spells its commands with dashes, esptool 4 with underscores.
$major = 0
if ((& $Esptool version 2>$null | Out-String) -match 'v(\d+)\.') { $major = [int]$Matches[1] }
function Cmd([string]$name) { if ($major -ge 5) { $name } else { $name -replace '-', '_' } }

# 3. Read the board's partition table and find its nvs partition, checked the
#    way scripts/lib/partition_table.py checks it.
$tableFile = Join-Path ([System.IO.Path]::GetTempPath()) ("partitions-" + [guid]::NewGuid() + '.bin')
try {
    Write-Host 'Reading the partition table from the board, to find its NVS...'
    & $Esptool --port $Port (Cmd 'read-flash') 0x8000 0xC00 $tableFile
    if ($LASTEXITCODE -ne 0) { throw "Could not read the board's partition table (above). Close any serial monitor. Nothing was erased or sent." }
    $data = [System.IO.File]::ReadAllBytes($tableFile)
} finally {
    Remove-Item $tableFile -ErrorAction SilentlyContinue
}

$entries = @(); $raw = New-Object System.Collections.Generic.List[byte]
for ($i = 0; $i + 32 -le [Math]::Min($data.Length, 0xC00); $i += 32) {
    $chunk = $data[$i..($i + 31)]
    if (@($chunk | Where-Object { $_ -ne 0xFF }).Count -eq 0) { break }
    if ($chunk[0] -eq 0xEB -and $chunk[1] -eq 0xEB) {
        $md5 = [System.Security.Cryptography.MD5]::Create().ComputeHash($raw.ToArray())
        if ([BitConverter]::ToString($md5) -ne [BitConverter]::ToString($chunk[16..31])) {
            throw 'The partition table read from the board fails its own MD5 check. Nothing was erased or sent.'
        }
        continue
    }
    if ($chunk[0] -ne 0xAA -or $chunk[1] -ne 0x50) { throw 'That is not an ESP32 partition table. Nothing was erased or sent.' }
    $entries += [pscustomobject]@{
        Type    = $chunk[2]
        Subtype = $chunk[3]
        Offset  = [BitConverter]::ToUInt32($data, $i + 4)
        Size    = [BitConverter]::ToUInt32($data, $i + 8)
        Label   = ([System.Text.Encoding]::ASCII.GetString($data, $i + 12, 16)).TrimEnd([char]0)
    }
    $raw.AddRange([byte[]]$chunk)
}
$nvs = @($entries | Where-Object { $_.Type -eq 1 -and $_.Subtype -eq 2 -and $_.Label -eq 'nvs' })
if ($nvs.Count -ne 1) { throw "The partition table has $($nvs.Count) nvs partitions named ""nvs""; expected one. Nothing was erased or sent." }
$n = $nvs[0]
if ($n.Offset -lt 0x9000 -or $n.Offset % 0x1000 -or $n.Size -eq 0 -or $n.Size % 0x1000 -or $n.Size -gt 0x100000) {
    throw "The nvs partition at $($n.Offset), $($n.Size) bytes, is not a region this erases. Nothing was erased or sent."
}
foreach ($e in $entries) {
    if ($e -ne $n -and $e.Offset -lt $n.Offset + $n.Size -and $n.Offset -lt $e.Offset + $e.Size) {
        throw "The nvs partition overlaps partition ""$($e.Label)"". Nothing was erased or sent."
    }
}

# 4. Erase it. esptool restarts the board, which then asks for its bundle.
$offset = '0x{0:x}' -f $n.Offset; $size = '0x{0:x}' -f $n.Size
Write-Host "Erasing NVS ($size bytes at $offset): the board's old identity, certificate, private key,"
Write-Host 'Wi-Fi networks and settings. The firmware stays. The new bundle brings the Wi-Fi back.'
& $Esptool --port $Port (Cmd 'erase-region') $offset $size
if ($LASTEXITCODE -ne 0) { throw 'Erasing NVS failed (above). Nothing was sent; run this again.' }
Start-Sleep -Seconds 3

# 5. Send the bundle.
Write-Host 'Sending bundle...'
$sp = New-Object System.IO.Ports.SerialPort $Port, 115200, None, 8, One
$sp.Open()
$sp.WriteLine($payload)
Start-Sleep -Seconds 2
$sp.Close()

Write-Host "Sent. The device stores it in NVS and reboots."
Write-Host ""
Write-Host "Keep the bundle until the serial monitor shows 'aws: connected', then delete it -"
Write-Host "it contains the device private key:"
Write-Host "  Remove-Item $Bundle"
