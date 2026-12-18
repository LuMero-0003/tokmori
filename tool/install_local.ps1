# Installs the newest dist\tokenmori-<version>-windows-x64.zip for the current
# user at %LOCALAPPDATA%\Programs\Tokenmori and starts it. A running Tokenmori
# is closed first. Settings (%APPDATA%\io.github.lumero\Tokenmori) are kept.
# Usage (repo root): powershell -ExecutionPolicy Bypass -File tool\install_local.ps1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$zip = Get-ChildItem (Join-Path $root 'dist') -Filter 'tokenmori-*-windows-x64.zip' |
    Sort-Object { [version]($_.Name -replace '^tokenmori-(\d+\.\d+\.\d+)-.*$', '$1') } |
    Select-Object -Last 1
if (-not $zip) { throw 'no dist\tokenmori-<version>-windows-x64.zip; run tool\release_windows.ps1 first' }

$target = Join-Path $env:LOCALAPPDATA 'Programs\Tokenmori'
$running = @(Get-Process tokmori -ErrorAction SilentlyContinue)
foreach ($p in $running) { Write-Host "closing tokmori pid $($p.Id) ($($p.Path))"; Stop-Process -Id $p.Id -Force }
if ($running.Count -gt 0) { Start-Sleep -Seconds 2 }

if (Test-Path $target) { Remove-Item $target -Recurse -Force }
New-Item -ItemType Directory -Force -Path $target | Out-Null
Expand-Archive -Path $zip.FullName -DestinationPath $target
if (-not (Test-Path (Join-Path $target 'tokmori.exe'))) { throw "tokmori.exe missing in $target" }

Start-Process (Join-Path $target 'tokmori.exe')
Write-Host "installed : $($zip.Name)"
Write-Host "location  : $target"
