# Fails unless the release APK is what it should be:
# - signed with the release key, and with nothing else;
# - it asks for exactly the permissions below;
# - it holds none of Google's ML Kit, Firebase, Play Services or their data
#   transport: these report to Google, and the phone app sends nothing
#   anywhere. Looks at the names and the contents of all files (manifest,
#   code, native libraries), and in R8's mapping for classes it renamed.
# What cannot be read is a failure too, never "nothing found".
# Usage: powershell -ExecutionPolicy Bypass -File tool\check_apk.ps1 -Apk <apk>
#   -Mapping <R8's mapping.txt>
#   -Badging <file with the output of `aapt2 dump badging`>
#   -Signature <file with the output of `apksigner verify --print-certs`>
param(
    [Parameter(Mandatory = $true)][string]$Apk,
    [Parameter(Mandatory = $true)][string]$Mapping,
    [Parameter(Mandatory = $true)][string]$Badging,
    [Parameter(Mandatory = $true)][string]$Signature
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

# SHA-256 of the release certificate, which is public: every APK holds it. A
# phone takes no update signed with another key.
$signer = 'a4e9690cdaa9e28f9c6e10d0a5c85b21e95f8fd0778512db93b9b003e9b1bc61'

$permissions = @(
    'android.permission.INTERNET',
    'android.permission.CAMERA',
    # The app's own update, which Android asks the user about
    'android.permission.REQUEST_INSTALL_PACKAGES',
    # WorkManager's own (the background job)
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.WAKE_LOCK',
    'android.permission.RECEIVE_BOOT_COMPLETED',
    'android.permission.FOREGROUND_SERVICE',
    # androidx.core: guards the app's own receivers, grants nothing
    'io.github.lumero.tokmori.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
)

# --- The signature
$certs = @(Get-Content -LiteralPath $Signature | Where-Object { $_ -match 'certificate SHA-256 digest' })
if ($certs.Count -ne 1) { throw "Expected one signing certificate, found $($certs.Count)" }
if ($certs[0] -notmatch 'certificate SHA-256 digest: ([0-9a-f]{64})\s*$') { throw 'The signing certificate cannot be read' }
if ($Matches[1] -ne $signer) { throw "The APK is not signed with the release key (certificate SHA-256 $($Matches[1]))" }

# --- The permissions
$asked = @()
foreach ($line in (Get-Content -LiteralPath $Badging)) {
    if ($line -notmatch 'permission') { continue }
    # Any other kind of line about one is not known here: a person has to look.
    if ($line -notmatch "^uses-permission: name='([^']+)'\s*$") { throw "Unknown permission line: $line" }
    $asked += $Matches[1]
}
$extra = @($asked | Where-Object { $permissions -notcontains $_ })
$missing = @($permissions | Where-Object { $asked -notcontains $_ })
if ($extra.Count -gt 0) { throw "The APK asks for more permissions than it should: $($extra -join ', ')" }
if ($missing.Count -gt 0) { throw "The APK lacks permissions: $($missing -join ', ')" }

# --- The mapping: whole, and of this very code
$latin1 = [System.Text.Encoding]::GetEncoding(28591)
$bytes = [System.IO.File]::ReadAllBytes((Resolve-Path $Mapping).ProviderPath)
$map = $latin1.GetString($bytes)
$header = [regex]::Match($map, '(?m)^# pg_map_id: ([0-9a-f]{64})\n# pg_map_hash: SHA-256 \1\n')
if (-not $header.Success) { throw 'The mapping has no id: not one that R8 wrote' }
$mapId = $header.Groups[1].Value
$start = $header.Index + $header.Length
$sha = [System.Security.Cryptography.SHA256]::Create()
try { $hash = -join ($sha.ComputeHash($bytes, $start, $bytes.Length - $start) | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
if ($hash -ne $mapId) { throw 'The mapping is not whole: its hash is another' }

# --- Google's services
$banned = New-Object System.Text.RegularExpressions.Regex 'com[./]google[./](?:mlkit|firebase|android[./](?:gms|datatransport))[\w./$]*|(?:mlkit|barhopper|firebaselogging)[\w.]*'
$found = New-Object System.Collections.Generic.SortedSet[string]
$manifest = $false
$dex = 0

$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Apk).ProviderPath)
try {
    foreach ($entry in $zip.Entries) {
        if ($banned.IsMatch($entry.FullName)) { [void]$found.Add("file $($entry.FullName)") }
        $memory = New-Object System.IO.MemoryStream
        $stream = $entry.Open()
        try { $stream.CopyTo($memory) } finally { $stream.Dispose() }
        $raw = $latin1.GetString($memory.ToArray())
        if ($entry.FullName -eq 'AndroidManifest.xml') { $manifest = $raw.Length -gt 0 }
        if ($entry.FullName -match '^classes\d*\.dex$') {
            $dex++
            if (-not $raw.StartsWith("dex`n")) { throw "$($entry.FullName) is not code" }
            # R8 writes the id of its mapping into the code.
            $ids = @([regex]::Matches($raw, '"pg-map-id":"([0-9a-f]+)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
            if ($ids.Count -ne 1 -or $ids[0] -ne $mapId) { throw "The mapping is not that of $($entry.FullName): from another build" }
        }
        # Without its zeros UTF-16 reads like the rest (the binary manifest).
        foreach ($match in $banned.Matches($raw.Replace("`0", ''))) { [void]$found.Add("$($entry.FullName): $($match.Value)") }
    }
} finally {
    $zip.Dispose()
}
if (-not $manifest) { throw 'The APK has no manifest' }
if ($dex -eq 0) { throw 'The APK has no code' }

$classes = 0
foreach ($line in $map.Substring($start).Split("`n")) {
    # Classes only ("name -> new name:"); their members are indented.
    if ($line.Length -eq 0 -or $line[0] -eq ' ' -or $line[0] -eq '#') { continue }
    $classes++
    if ($banned.IsMatch($line)) { [void]$found.Add("class $(($line -split ' ')[0])") }
}
if ($classes -eq 0) { throw 'The mapping names no class' }
if ($found.Count -gt 0) {
    $first = @($found | Select-Object -First 20)
    throw "The APK holds Google services ($($found.Count) traces):`n$($first -join "`n")"
}
Write-Host "Signed with the release key; $($asked.Count) permissions, all expected."
Write-Host "No ML Kit, Firebase, Play Services or data transport in $dex dex file(s) and $classes mapped classes."
