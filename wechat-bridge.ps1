param(
    [Parameter(Mandatory=$true)]
    [string]$Message
)

$ErrorActionPreference = "Stop"
$CLAUDE_DIR = Join-Path $env:USERPROFILE ".claude\projects"
$SCRIPTS_DIR = if ($env:CLAUDE_BRIDGE_SCRIPTS) { $env:CLAUDE_BRIDGE_SCRIPTS } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$AI_MODEL = if ($env:OLLAMA_MODEL) { $env:OLLAMA_MODEL } else { "qwen3.5:9b" }
$CANONICAL_NAME = if ($env:CLAUDE_CANONICAL_PROJECT) { $env:CLAUDE_CANONICAL_PROJECT } else { "-Users-" + $env:USERNAME }
$SYNCTHING_EXE = if ($env:SYNCTHING_PATH) { $env:SYNCTHING_PATH } else { "syncthing" }

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8


function Get-SyncthingApiKey {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Syncthing\config.xml"),
        (Join-Path $env:USERPROFILE "AppData\Local\Syncthing\config.xml")
    ) | Select-Object -Unique

    foreach ($path in $candidates) {
        if (-not (Test-Path $path)) { continue }
        try {
            $cfg = [xml](Get-Content -LiteralPath $path -Raw -Encoding UTF8)
            $key = [string]$cfg.configuration.gui.apikey
            if ($key) { return $key.Trim() }
        } catch { }
    }
    throw "Syncthing API key not found in local config.xml"
}

function Invoke-SyncRescan {
    Start-Job -ScriptBlock {
        Start-Sleep -Seconds 3
        & $using:SYNCTHING_EXE cli rescan 2>$null
    } | Out-Null
}

# -- AI intent parser (Ollama) --
function Invoke-AIParse {
    param([string]$Msg)

    $sys = @"
You are a command parser for a WeChat bot controlling a Windows machine. Given a user's Chinese/English natural language message (starting with !), extract the structured intent.

Available commands and their params:
- resume:  { keyword: string|null }  -- find a past session by topic/keyword and resume it
- new:     { prompt: string|null }   -- start a brand-new session with the given task
- list:    { keyword: string|null, all: bool } -- search sessions; set all=true only when user says "all"
- status:  {}                        -- show machine status (GPU, RAM, disk, uptime)
- sync:    {}                        -- backup to E: + force Syncthing rescan
- restore: { index: int|null }       -- list or restore backups from E:\backups\claude\
- exec:    { command: string }       -- run a shell command on Windows
- clear:   {}                        -- archive current session
- help:    {}                        -- show available commands

RULES:
- If the user says "restore 0" or "restore the latest", set index=0.
- If the user says "restore" with no arg, set index to null (list mode).
- If you are unsure, default to keyword=null for resume and prompt=null for new.

Respond with ONLY this JSON structure, no other text:
{"command":"...","params":{...}}
"@

    $body = [ordered]@{
        model  = $AI_MODEL
        stream = $false
        system = $sys
        prompt = $Msg
    } | ConvertTo-Json -Compress -Depth 3

    try {
        $resp = Invoke-RestMethod -Uri "http://localhost:11434/api/generate" `
            -Method POST -Body $body -ContentType "application/json" -TimeoutSec 10
        $raw = $resp.response
        if ($raw -and $raw.Trim().Length -gt 2) {
            $ai = $raw | ConvertFrom-Json
            if ($ai.command) { return $ai }
        }
        return $null
    } catch {
        return $null
    }
}

# -- Normalize: full-width ! (U+FF01) -> half-width ! (U+0021) --
if ($Message.Length -gt 0 -and $Message[0] -eq [char]0xFF01) {
    $Message = "!" + $Message.Substring(1)
}

# -- ! command routing --
if ($Message.StartsWith("!")) {
    $parts = $Message -split "\s+", 2
    $cmd = $parts[0].ToLower()
    $arg = if ($parts.Count -gt 1) { $parts[1] } else { "" }

    # AI intent parsing (best-effort, fall back to literal $arg)
    $ai = Invoke-AIParse $Message

    switch ($cmd) {

        "!resume" {
            $keyword = if ($ai -and $ai.params.keyword) { $ai.params.keyword } elseif ($arg) { $arg } else { $null }

            if ($keyword) {
                Write-Output "AI: searching session about '$keyword'..."
                $matched = @(& "$SCRIPTS_DIR\session-search.ps1" -Keyword $keyword 2>$null)
                $resumeLine = $matched | Where-Object { $_ -match '^!resume\s+' } | Select-Object -First 1
                if ($resumeLine -and $resumeLine -match '^!resume\s+([0-9a-fA-F-]{36})\s+') {
                    $fullId = $Matches[1]
                    Write-Output "Resuming $fullId..."
                    claude --resume $fullId -p "continue" --permission-mode bypassPermissions
                } else {
                    Write-Output "No session matching '$keyword'"
                }
            } else {
                Write-Output "[Resuming latest session...]"
                claude --continue -p "continue" --permission-mode bypassPermissions
            }
            Invoke-SyncRescan
        }

        "!new" {
            $prompt = if ($ai -and $ai.params.prompt) { $ai.params.prompt } elseif ($arg) { $arg } else { "Hello" }
            Write-Output "AI: new session -- $prompt"
            claude -p $prompt --permission-mode bypassPermissions
            Invoke-SyncRescan
        }

        "!list" {
            $showAll = if ($ai -and $ai.params.all) { $ai.params.all } else { $arg -eq "all" }
            $kw = if ($ai -and $ai.params.keyword) { $ai.params.keyword } elseif ($arg -and -not $showAll) { $arg } else { $null }

            if ($showAll) {
                & "$SCRIPTS_DIR\session-search.ps1" -All
            } elseif ($kw) {
                & "$SCRIPTS_DIR\session-search.ps1" -Keyword $kw
            } else {
                & "$SCRIPTS_DIR\session-search.ps1" -Count 10
            }
        }

        "!status" {
            Write-Output "$env:COMPUTERNAME (Win)"
            $gpu = & nvidia-smi --query-gpu=temperature.gpu,memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits 2>$null
            if ($gpu) {
                $g = $gpu -split ',' | ForEach-Object { $_.Trim() }
                Write-Output "GPU: $($g[0])C, VRAM $($g[1])/$($g[2]) MiB, util $($g[3])%"
            }
            $os = Get-CimInstance Win32_OperatingSystem
            $ramU = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
            $ramT = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
            Write-Output "RAM: ${ramU}GB / ${ramT}GB"
            $disk = Get-PSDrive C
            Write-Output "Disk C: $([math]::Round($disk.Free/1GB,1))GB free"
            $up = (Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
            Write-Output "Uptime: $($up.Days)d $($up.Hours)h $($up.Minutes)m"

            # -- Syncthing health check --
            $stKey = Get-SyncthingApiKey
            $stHdr = @{"X-API-Key" = $stKey}
            try {
                $conns = Invoke-RestMethod -Uri "http://localhost:8384/rest/system/connections" -Headers $stHdr -TimeoutSec 5
                $connected = 0
                $total = 0
                foreach ($p in $conns.connections.PSObject.Properties) {
                    $total++
                    if ($p.Value.connected) { $connected++ }
                }
                $st = Invoke-RestMethod -Uri "http://localhost:8384/rest/db/status?folder=claude-projects" -Headers $stHdr -TimeoutSec 5
                $errs = Invoke-RestMethod -Uri "http://localhost:8384/rest/system/error" -Headers $stHdr -TimeoutSec 5

                # Conflict file count (session divergence)
                $confCount = @(Get-ChildItem (Join-Path $CLAUDE_DIR $CANONICAL_NAME) -Filter "*.sync-conflict-*" -ErrorAction SilentlyContinue).Count
                if ($connected -gt 0) {
                    Write-Output "Sync: OK ($connected/$total peers, state=$($st.state), pending=$($st.needFiles))"
                    if ($confCount -gt 0) {
                        Write-Output "Conflicts: $confCount session(s) diverged - run !sync to merge"
                    }
                } else {
                    Write-Output "Sync: !! DISCONNECTED !! (0/$total peers) - devices not syncing"
                }
                if ($st.errors -gt 0 -or $st.pullErrors -gt 0) {
                    Write-Output "Sync ERRORS: folder=$($st.errors) pull=$($st.pullErrors)"
                }
                if ($errs.errors -and $errs.errors.Count -gt 0) {
                    $lastErr = $errs.errors[-1].message
                    if ($lastErr.Length -gt 80) { $lastErr = $lastErr.Substring(0, 80) + "..." }
                    Write-Output "Last err: $lastErr"
                }
            } catch {
                Write-Output "Sync: !! Syncthing API unreachable !!"
            }
        }

        "!sync" {
            Write-Output "Merge + Normalize + Backup + Sync..."
            # 1. Merge session conflicts (lossless) BEFORE anything else
            $mergeResult = & "$SCRIPTS_DIR\merge-conflicts.ps1" 2>&1
            Write-Output $mergeResult
            # 2. Merge sessions from all project dirs
            $normResult = & "$SCRIPTS_DIR\normalize-sessions.ps1" 2>&1
            Write-Output $normResult
            # 3. Backup to E: drive
            $backupResult = & "$SCRIPTS_DIR\backup-claude.ps1" 2>&1
            Write-Output $backupResult
            # 4. Syncthing rescan
            $apiKey = Get-SyncthingApiKey
            $result = Invoke-RestMethod -Uri "http://localhost:8384/rest/db/scan?folder=claude-projects" -Method POST -Headers @{"X-API-Key"=$apiKey} -TimeoutSec 10 2>&1
            Write-Output "Sync done."
        }

        "!restore" {
            $backupArg = if ($ai -and $null -ne $ai.params.index) {
                [string]$ai.params.index
            } elseif ($arg) {
                $arg
            } else {
                ""
            }
            & "$SCRIPTS_DIR\restore-claude.ps1" -BackupName $backupArg 2>&1
        }

        "!exec" {
            $shellCmd = if ($ai -and $ai.params.command) { $ai.params.command } else { $arg }
            if ($shellCmd) {
                cmd /c $shellCmd 2>&1
            } else {
                Write-Output "Usage: !exec <command>"
            }
        }

        "!clear" {
            $latest = Get-ChildItem "$CLAUDE_DIR\*\*.jsonl" |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latest) {
                Move-Item $latest.FullName ($latest.FullName -replace '\.jsonl$', '.cleared.jsonl')
                Write-Output "Archived: $($latest.BaseName)"
            } else {
                Write-Output "No session to clear."
            }
        }

        "!help" {
            Write-Output "Commands:"
            Write-Output "  !resume [topic]  - resume session"
            Write-Output "  !new [task]      - new session"
            Write-Output "  !list [keyword]  - search sessions"
            Write-Output "  !status          - machine status"
            Write-Output "  !sync            - backup to E: + sync"
            Write-Output "  !restore [n]     - restore backup (no arg = list)"
            Write-Output "  !exec <cmd>      - run command"
            Write-Output "  !clear           - archive session"
            Write-Output "  !help            - this"
        }

        default {
            Write-Output "Unknown: $cmd. Try !help"
        }
    }
}
else {
    # -- plain text -> claude --continue --
    claude --continue -p $Message --permission-mode bypassPermissions 2>&1
    Invoke-SyncRescan
}
