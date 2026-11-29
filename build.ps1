<#
.SYNOPSIS
    Bundle vps_init/lib/*.sh and vps_init/modules/*.sh into a single LF init.sh file.
.EXAMPLE
    .\vps_init\build.ps1
    .\vps_init\build.ps1 -OutFile .\dist\init.sh
#>
param(
    [string]$OutFile = (Join-Path $PSScriptRoot 'build\init.sh')
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

if ([System.IO.Path]::IsPathRooted($OutFile)) {
    $OutFile = [System.IO.Path]::GetFullPath($OutFile)
} else {
    $OutFile = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $OutFile))
}

$parts = @()
$parts += Get-ChildItem -Path (Join-Path $PSScriptRoot 'lib') -Filter '*.sh' | Sort-Object Name
$parts += Get-ChildItem -Path (Join-Path $PSScriptRoot 'modules') -Filter '*.sh' | Sort-Object Name

if ($parts.Count -eq 0) {
    throw 'No module files found under vps_init/lib or vps_init/modules.'
}

Write-Host "Bundling $($parts.Count) modules..."

$sb = New-Object System.Text.StringBuilder
$first = $true

foreach ($f in $parts) {
    $raw = [System.IO.File]::ReadAllText($f.FullName, $utf8NoBom)
    $normalized = ($raw -replace "`r`n", "`n" -replace "`r", "`n").TrimEnd("`n")
    $fileLines = ($normalized -split "`n").Count
    $rel = $f.FullName.Substring($PSScriptRoot.Length + 1) -replace '\\', '/'
    Write-Host ("  + {0,-28} ({1,4} lines)" -f $rel, $fileLines)

    if ($first) {
        $first = $false
        $arr = $normalized -split "`n"
        [void]$sb.Append($arr[0]).Append("`n")
        [void]$sb.Append('# [AUTO-GENERATED] Built by vps_init/build.ps1 - edit source files under vps_init/lib/ or vps_init/modules/').Append("`n")
        for ($i = 1; $i -lt $arr.Count; $i++) {
            [void]$sb.Append($arr[$i]).Append("`n")
        }
    } else {
        [void]$sb.Append("`n")
        $arr = $normalized -split "`n"
        $startIdx = if ($arr.Count -gt 0 -and $arr[0] -match '^#!') { 1 } else { 0 }
        for ($i = $startIdx; $i -lt $arr.Count; $i++) {
            [void]$sb.Append($arr[$i]).Append("`n")
        }
    }
}

$outDir = Split-Path -Parent $OutFile
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
}

$finalText = $sb.ToString()
[System.IO.File]::WriteAllText($OutFile, $finalText, $utf8NoBom)

$gitBash = 'C:\Program Files\Git\bin\bash.exe'
if (Test-Path $gitBash) {
    $bashPath = ($OutFile -replace '\\', '/') -replace '^([A-Za-z]):', '/$1'
    & $gitBash -n $bashPath
    if ($LASTEXITCODE -ne 0) {
        throw "bash -n syntax check failed (exit=$LASTEXITCODE)"
    }
}

$bytes = [System.IO.File]::ReadAllBytes($OutFile)
$totalLines = ($bytes | Where-Object { $_ -eq 10 }).Count
Write-Host "Build succeeded: $OutFile ($totalLines lines, $($bytes.Length) bytes, LF)"
