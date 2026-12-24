# Builds the signed phone app for the GitHub Release:
#   dist\tokenmori-<version>-android.apk
#   dist\SHA256SUMS.txt                  (its line; this version's others stay)
# Run it after release_windows.ps1, which writes SHA256SUMS.txt anew.
# Needs app\android\key.properties (ignored by git) with the release key: a
# phone takes no update signed with another one.
# Usage (repo root): powershell -ExecutionPolicy Bypass -File tool\release_android.ps1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'app'
$flutter = 'flutter'
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    $flutter = 'C:\src\flutter\bin\flutter.bat'
}

# The key must be there, and must not be in git.
if (-not (Test-Path (Join-Path $app 'android\key.properties'))) {
    throw 'app\android\key.properties is missing: no release build without the signing key.'
}
$tracked = @(& git -C $root ls-files -- '*.jks' '*.keystore' '*.p12' '*key.properties')
if ($LASTEXITCODE -ne 0) { throw "git ls-files failed ($LASTEXITCODE)" }
if ($tracked.Count -gt 0) { throw "Signing files are tracked by git: $($tracked -join ', ')" }

$versionLine = Select-String -Path (Join-Path $app 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)(\+\d+)?\s*$' | Select-Object -First 1
if (-not $versionLine) { throw 'version x.y.z(+build) not found in app\pubspec.yaml' }
$version = $versionLine.Matches[0].Groups[1].Value

$sdk = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, 'C:\src\android-sdk') | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $sdk) { throw 'Android SDK not found (set ANDROID_HOME)' }
$tools = Get-ChildItem (Join-Path $sdk 'build-tools') | Sort-Object { [version]($_.Name -replace '[^\d.].*$') } | Select-Object -Last 1
if (-not $env:JAVA_HOME) { $env:JAVA_HOME = 'C:\Program Files\Android\Android Studio\jbr' }

Push-Location $app
try {
    # Phones only: x86_64 is for emulators and a third of the size.
    & $flutter build apk --release -t lib/main_mobile.dart --target-platform android-arm,android-arm64
    if ($LASTEXITCODE -ne 0) { throw "flutter build failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}
$built = Join-Path $app 'build\app\outputs\flutter-apk\app-release.apk'

# What the APK says about itself: name, version and what it may do.
$badging = & (Join-Path $tools.FullName 'aapt2.exe') dump badging $built
if ($LASTEXITCODE -ne 0) { throw "aapt2 failed ($LASTEXITCODE)" }
if (-not ($badging -match "^package: name='io\.github\.lumero\.tokmori' .*versionName='$([regex]::Escape($version))'")) { throw "The APK is not version $version" }
if ($badging -match '^application-debuggable') { throw 'The APK is a debug build' }
if (-not ($badging -match "^native-code: 'arm64-v8a' 'armeabi-v7a'$")) { throw 'The APK is not for arm64-v8a and armeabi-v7a alone' }
$allowed = @(
    'android.permission.INTERNET',
    'android.permission.CAMERA',
    # WorkManager's own (the background job)
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.WAKE_LOCK',
    'android.permission.RECEIVE_BOOT_COMPLETED',
    'android.permission.FOREGROUND_SERVICE',
    # androidx.core: guards the app's own receivers, grants nothing
    'io.github.lumero.tokmori.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
)
$asked = @($badging | ForEach-Object { if ($_ -match "^uses-permission[^:]*: name='([^']+)'") { $Matches[1] } })
$extra = @($asked | Where-Object { $allowed -notcontains $_ })
if ($extra.Count -gt 0) { throw "The APK asks for more than it should: $($extra -join ', ')" }

# And none of the services that report to Google.
& (Join-Path $PSScriptRoot 'check_apk.ps1') -Apk $built -Mapping (Join-Path $app 'build\app\outputs\mapping\release\mapping.txt')

$signature = & (Join-Path $tools.FullName 'apksigner.bat') verify --print-certs $built
if ($LASTEXITCODE -ne 0) { throw "The APK's signature is not valid" }
$cert = @($signature | ForEach-Object { if ($_ -match 'certificate SHA-256 digest: ([0-9a-f]{64})') { $Matches[1] } })
if ($cert.Count -ne 1) { throw 'Expected one signing certificate' }
if ($signature -match 'CN=Android Debug') { throw 'The APK is signed with the debug key' }

$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$name = "tokenmori-$version-android.apk"
$apk = Join-Path $dist $name
Copy-Item $built $apk -Force
$hash = (Get-FileHash -Algorithm SHA256 -Path $apk).Hash.ToLowerInvariant()

$sums = Join-Path $dist 'SHA256SUMS.txt'
$lines = @()
if (Test-Path $sums) {
    $lines = @(Get-Content $sums | Where-Object {
        $_ -match "\stokenmori-$([regex]::Escape($version))-" -and -not $_.EndsWith($name)
    })
}
$lines += "$hash  $name"
[System.IO.File]::WriteAllText($sums, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding $false))

Write-Host "version : $version"
Write-Host "apk     : $apk"
Write-Host "size    : $((Get-Item $apk).Length)"
Write-Host "sha256  : $hash"
Write-Host "signer  : $($cert[0]) (certificate SHA-256)"
