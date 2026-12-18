# Builds the Windows release and writes the GitHub Release assets:
#   dist\tokenmori-<version>-windows-x64.zip
#   dist\tokenmori-<version>-setup.exe   (when Inno Setup 6 is installed)
#   dist\SHA256SUMS.txt                  (one line per file)
# The zip holds the Release folder at its root plus version.txt (x.y.z), which
# the updater compares with the release tag before installing.
# Usage (repo root): powershell -ExecutionPolicy Bypass -File tool\release_windows.ps1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'app'
$flutter = 'flutter'
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    $flutter = 'C:\src\flutter\bin\flutter.bat'
}

$versionLine = Select-String -Path (Join-Path $app 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)(\+\d+)?\s*$' | Select-Object -First 1
if (-not $versionLine) { throw 'version x.y.z(+build) not found in app\pubspec.yaml' }
$version = $versionLine.Matches[0].Groups[1].Value

Push-Location $app
try {
    & $flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

$release = Join-Path $app 'build\windows\x64\runner\Release'
if (-not (Test-Path (Join-Path $release 'tokmori.exe'))) { throw "tokmori.exe not found in $release" }
$exeVersion = (Get-Item (Join-Path $release 'tokmori.exe')).VersionInfo.ProductVersion
if (-not $exeVersion -or -not $exeVersion.StartsWith($version)) { throw "tokmori.exe reports version '$exeVersion', expected $version" }
[System.IO.File]::WriteAllText((Join-Path $release 'version.txt'), $version, (New-Object System.Text.UTF8Encoding $false))

$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$zipName = "tokenmori-$version-windows-x64.zip"
$zip = Join-Path $dist $zipName
if (Test-Path $zip) { Remove-Item $zip -Force }
# Files (and version.txt) at the zip root, as the updater expects.
Compress-Archive -Path (Join-Path $release '*') -DestinationPath $zip

$hash = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash.ToLowerInvariant()
$sumLines = "$hash  $zipName`n"

# The installer (installer\tokenmori.iss), built from the same Release folder.
$iscc = @(
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'),
    $(if (${env:ProgramFiles(x86)}) { Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe' })
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $iscc) {
    $onPath = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($onPath) { $iscc = $onPath.Source }
}
$setup = $null
if ($iscc) {
    $setupName = "tokenmori-$version-setup.exe"
    $setup = Join-Path $dist $setupName
    if (Test-Path $setup) { Remove-Item $setup -Force }
    & $iscc /Qp "/DAppVersion=$version" "/DSourceDir=$release" "/DOutputDir=$dist" (Join-Path $root 'installer\tokenmori.iss')
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }
    if (-not (Test-Path $setup)) { throw "ISCC did not write $setup" }
    $setupHash = (Get-FileHash -Algorithm SHA256 -Path $setup).Hash.ToLowerInvariant()
    $sumLines += "$setupHash  $setupName`n"
} else {
    Write-Host 'Inno Setup 6 (ISCC.exe) not found: installer skipped. Install it from https://jrsoftware.org/isdl.php to build the setup.'
}

$sums = Join-Path $dist 'SHA256SUMS.txt'
[System.IO.File]::WriteAllText($sums, $sumLines, (New-Object System.Text.UTF8Encoding $false))

Write-Host "version : $version"
Write-Host "zip     : $zip"
Write-Host "sha256  : $hash"
if ($setup) {
    Write-Host "setup   : $setup"
    Write-Host "sha256  : $setupHash"
}
