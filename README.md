# 0xRC Dux plugins

Plugins for [Dux Shell / DMS](https://github.com/AvengeMedia/DankMaterialShell). One folder per plugin.

| Plugin | ID | Type | What it does |
|---|---|---|---|
| [AIUsage](AIUsage) | `aiUsage` | Desktop widget | Plan usage for Claude Code, Codex and opencode, styled like the System Monitor widget |

## Install

```sh
./link.sh
```

Symlinks each plugin into `~/.config/DankMaterialShell/plugins/<id>` and asks the shell to rescan. Then enable the plugin in Settings → Plugins and add the widget from Desktop widgets. Edits in this repo apply live; reload with `dms ipc call plugins reload <id>`.

## AIUsage

- **Claude**: weekly and 5h limits from Anthropic's OAuth usage endpoint, using the token Claude Code stores in `~/.claude/.credentials.json`. Responses are cached for 3 minutes in `~/.cache/ai-usage-claude.json`, and `retry-after` is respected on 429s. The token is never refreshed by the widget; run `claude` if it says the token expired.
- **Codex**: limits from the newest `~/.codex/sessions` log. Codex only writes them during a session, so the tile shows how old they are.
- **opencode**: tokens and cost from `~/.local/share/opencode/opencode.db` (read-only).

`AIUsage/ai-usage.py` prints the data as JSON and can be run on its own (`./AIUsage/ai-usage.py claude codex`).

Logos: [lobehub/lobe-icons](https://github.com/lobehub/lobe-icons) (MIT).
