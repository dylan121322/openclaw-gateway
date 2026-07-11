param(
    [string]$ClaudeDir = (Join-Path $env:USERPROFILE ".claude\projects"),
    [int]$Count = 10,
    [string]$Keyword,
    [switch]$All
)

$ErrorActionPreference = "SilentlyContinue"

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$projectDirs = Get-ChildItem -Path $ClaudeDir -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '-Users-' }

$results = @()

foreach ($projDir in $projectDirs) {
    $jsonlFiles = Get-ChildItem -Path $projDir.FullName -Filter "*.jsonl" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '\.(cleared|usage|bak|merged|win)\.' } |
        Sort-Object LastWriteTime -Descending

    foreach ($file in $jsonlFiles) {
        $sessionId = $file.BaseName.Substring(0, [Math]::Min(8, $file.BaseName.Length))
        $date = $file.LastWriteTime.ToString("MM-dd HH:mm")
        $firstUserMsg = ""
        $allText = ""

        Get-Content -Path $file.FullName -TotalCount 200 -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $obj = $_ | ConvertFrom-Json
                if ($obj.message.role -eq "user") {
                    $c = $obj.message.content
                    if ($null -eq $c) { return }

                    if ($c -is [array]) {
                        $c = ($c | Where-Object { $_.type -eq "text" } | ForEach-Object { $_.text }) -join " "
                    }
                    $c = "$c".Trim()
                    if (-not $c) { return }

                    $allText += " $c"

                    if (-not $firstUserMsg) {
                        if ($c -match '^<|<system-|<local-|Caveat:|The messages below|^\s*$') {
                            return
                        }
                        $firstUserMsg = $c
                    }
                }
            } catch { }
        }

        if (-not $firstUserMsg) {
            Get-Content -Path $file.FullName -TotalCount 200 -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object {
                if (-not $firstUserMsg) {
                    try {
                        $obj = $_ | ConvertFrom-Json
                        if ($obj.message.role -eq "user") {
                            $c = $obj.message.content
                            if ($c -is [array]) {
                                $c = ($c | Where-Object { $_.type -eq "text" } | ForEach-Object { $_.text }) -join " "
                            }
                            $c = "$c".Trim()
                            if ($c) { $firstUserMsg = $c }
                        }
                    } catch { }
                }
            }
        }

        if (-not $firstUserMsg) { continue }

        $display = $firstUserMsg -replace '\s+', ' '
        if ($display.Length -gt 50) { $display = $display.Substring(0, 47) + "..." }

        $results += [PSCustomObject]@{
            Id      = $sessionId
            FullId  = ($file.BaseName -replace '\.(win|bak|merged|cleared).*$', '')
            Date    = $date
            RawDate = $file.LastWriteTime
            Message = $display
            AllText = $allText
        }
    }
}

$results = @($results)

# Deduplicate: same session ID (.jsonl vs .win.jsonl from dual-machine sync)
# Keep the most recent file for each session
$seen = @{}
$deduped = @()
foreach ($r in ($results | Sort-Object RawDate -Descending)) {
    if (-not $seen.ContainsKey($r.FullId)) {
        $seen[$r.FullId] = $true
        $deduped += $r
    }
}
$results = $deduped

# Keyword filter
if ($Keyword) {
    $results = @($results | Where-Object {
        $_.Message -like "*$Keyword*" -or $_.AllText -like "*$Keyword*"
    })
}

if (-not $All -and -not $Keyword) {
    if ($results.Count -gt $Count) {
        $results = @($results | Select-Object -First $Count)
    }
}

if ($results.Count -eq 0) {
    Write-Output "No sessions found."
} else {
    Write-Output "=== $($results.Count) sessions ==="
    foreach ($r in $results) {
        Write-Output "!resume $($r.FullId)  |  $($r.Date)  |  $($r.Message)"
    }
}
