# Fails when an APK holds Google's ML Kit, Firebase, Play Services or their
# data transport: these report to Google, and the phone app sends nothing
# anywhere. Looks at the names and the contents of all files (manifest, code,
# native libraries), and in R8's mapping for classes it renamed.
# Usage: powershell -ExecutionPolicy Bypass -File tool\check_apk.ps1 -Apk <apk> -Mapping <mapping.txt>
param(
    [Parameter(Mandatory = $true)][string]$Apk,
    [Parameter(Mandatory = $true)][string]$Mapping
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$banned = New-Object System.Text.RegularExpressions.Regex 'com[./]google[./](?:mlkit|firebase|android[./](?:gms|datatransport))[\w./$]*|(?:mlkit|barhopper|firebaselogging)[\w.]*'
$latin1 = [System.Text.Encoding]::GetEncoding(28591)
$found = New-Object System.Collections.Generic.SortedSet[string]

$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Apk).ProviderPath)
try {
    foreach ($entry in $zip.Entries) {
        if ($banned.IsMatch($entry.FullName)) { [void]$found.Add("file $($entry.FullName)") }
        $memory = New-Object System.IO.MemoryStream
        $stream = $entry.Open()
        try { $stream.CopyTo($memory) } finally { $stream.Dispose() }
        # Without its zeros UTF-16 reads like the rest (the binary manifest).
        $text = $latin1.GetString($memory.ToArray()).Replace("`0", '')
        foreach ($match in $banned.Matches($text)) { [void]$found.Add("$($entry.FullName): $($match.Value)") }
    }
} finally {
    $zip.Dispose()
}
foreach ($line in [System.IO.File]::ReadLines((Resolve-Path $Mapping).ProviderPath)) {
    # Classes only ("name -> new name:"); their members are indented.
    if ($line.Length -gt 0 -and $line[0] -ne ' ' -and $line[0] -ne '#' -and $banned.IsMatch($line)) {
        [void]$found.Add("class $(($line -split ' ')[0])")
    }
}
if ($found.Count -gt 0) {
    $first = @($found | Select-Object -First 20)
    throw "The APK holds Google services ($($found.Count) traces):`n$($first -join "`n")"
}
Write-Host 'No ML Kit, Firebase, Play Services or data transport in the APK.'
