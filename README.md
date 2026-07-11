# OpenClaw Gateway

WeChat bot bridge that routes Chinese/English natural language messages to
Claude Code commands on a Windows machine. Designed as the message-routing
layer between WeChat (via OpenClaw) and the Claude Code CLI.

## Files

```
openclaw-gateway/
├── wechat-bridge.ps1     # Command router + AI intent parser
├── session-search.ps1    # Session listing and keyword search
└── README.md
```

## Commands

| Command | Function |
|---------|----------|
| `!resume [topic]` | Find a session by topic and resume it |
| `!new [task]` | Start a new session |
| `!list [keyword]` | List or search sessions |
| `!status` | Machine health + Syncthing status |
| `!sync` | Merge → normalize → backup → sync |
| `!restore [n]` | List or restore from backups |
| `!exec <cmd>` | Run a Windows shell command |
| `!clear` | Archive the latest session |
| `!help` | Show available commands |

Full-width `！` (U+FF01) is automatically normalized to half-width `!`.

Natural language arguments are parsed by a local Ollama instance; if parsing
fails the raw argument is passed through verbatim.

## Deployment

### 1. Place scripts in the same directory

```powershell
copy wechat-bridge.ps1 session-search.ps1 %USERPROFILE%\.claude\scripts\
```

### 2. Environment variables

| Variable | Default | Purpose |
|----------|---------|---------|
| `CLAUDE_BRIDGE_SCRIPTS` | (script directory) | Path to bridge helper scripts |
| `CLAUDE_CANONICAL_PROJECT` | `-Users-<USERNAME>` | Session project directory name |
| `OLLAMA_MODEL` | `qwen3.5:9b` | Model for AI intent parsing |
| `SYNCTHING_PATH` | `syncthing` | Path to Syncthing executable |

### 3. Session sync scripts (external dependency)

The `!sync` command calls external scripts for merge, normalize, backup, and
Syncthing rescan. These scripts must be present at `$env:CLAUDE_BRIDGE_SCRIPTS`:

- `merge-conflicts.ps1`
- `normalize-sessions.ps1`
- `backup-claude.ps1`
- `restore-claude.ps1`

These are maintained in the
[claude-infra](https://github.com/dylan121322/claude-infra) repository.

### 4. Wire into OpenClaw

Configure OpenClaw to invoke `wechat-bridge.ps1` with the incoming message:

```powershell
powershell -ExecutionPolicy Bypass -File wechat-bridge.ps1 -Message "..."
```

## AI Intent Parsing

Uses Ollama (`qwen3.5:9b` by default) to extract structured intent from
natural language:

```
"！resume 关于sync的那个session"
→ {"command": "resume", "params": {"keyword": "sync"}}
```

Falls back to literal argument parsing when Ollama is unavailable.

## Machine requirements

- Windows with PowerShell 5.1+
- Claude Code CLI on PATH
- Ollama (optional, for NLU parsing)
- Syncthing (optional, for health checks)
