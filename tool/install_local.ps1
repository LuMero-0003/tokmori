# Installs the newest dist\tokenmori-<version>-setup.exe for the current user,
# silently, the way a user's install works: Setup installs to
# %LOCALAPPDATA%\Programs\Tokenmori (or where it was installed before), closes
# only the Tokenmori running from there (through the app's own quit path), keeps
# its uninstaller and the settings, and refuses a folder holding other files.
# Then the installed app is started.
# Usage (repo root): powershell -ExecutionPolicy Bypass -File tool\install_local.ps1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$setup = Get-ChildItem (Join-Path $root 'dist') -Filter 'tokenmori-*-setup.exe' |
    Sort-Object { [version]($_.Name -replace '^tokenmori-(\d+\.\d+\.\d+)-.*$', '$1') } |
    Select-Object -Last 1
if (-not $setup) { throw 'no dist\tokenmori-<version>-setup.exe; run tool\release_windows.ps1 first' }

$log = Join-Path $env:TEMP "tokenmori-install-local.log"
$p = Start-Process $setup.FullName -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`"" -PassThru -Wait
if ($p.ExitCode -ne 0) {
    throw "Setup failed (exit $($p.ExitCode)); see $log. If Tokenmori 0.1.3 or older is running, quit it from the tray menu first."
}

$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{BDF8380C-2011-4B26-A0FA-0E6231EDC200}_is1'
$target = (Get-ItemProperty $key).InstallLocation
$exe = Join-Path $target 'tokmori.exe'
if (-not (Test-Path $exe)) { throw "tokmori.exe missing in $target" }
Start-Process $exe
Write-Host "installed : $($setup.Name)"
Write-Host "location  : $target"
