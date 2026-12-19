# AI Usage

A Dux Shell desktop widget that shows your plan usage for Claude Code, Codex and opencode, in the same tile style as the built-in System Monitor widget.

![AI Usage widget](assets/screenshot.png)

## What each tile shows

| Tool | Big number + bar | Small line | Source |
|---|---|---|---|
| **Claude** | Weekly limit used, time until it resets | 5h limit and its reset | Anthropic's OAuth usage endpoint, with the token Claude Code stores in `~/.claude/.credentials.json` |
| **Codex** | Weekly limit used, time until it resets | 5h limit (when your plan has one), and how old the numbers are | The newest log in `~/.codex/sessions` |
| **opencode** | Tokens used today | Cost today, tokens and cost over 7 days | `~/.local/share/opencode/opencode.db`, opened read-only |

The bar turns amber at 75% and red at 90%. Tools that aren't installed don't get a tile.

## Install

Add the registry `https://github.com/oscarrc/0xRC-dux-plugins.git` in Settings → Plugins → Manage Registries, then install **AI Usage** from the plugin browser (or `dms plugins install aiUsage`). Add it to your desktop from Desktop widgets.

Requires `python3` (standard library only).

## Settings

- Show or hide Claude, Codex and opencode
- Refresh interval (1–60 min, default 5). Clicking the widget refreshes it straight away.
- Background opacity

Make the widget at least 400px wide to lay the tiles out in two columns.

## Notes

- **Claude** responses are cached for 3 minutes in `~/.cache/ai-usage-claude.json`, so a widget on every screen doesn't trip Anthropic's rate limit. On a 429 the widget waits as long as `retry-after` says, and keeps showing the last numbers with their age.
- **Claude's token is never refreshed by the widget**, because that would rotate Claude Code's own login. If the tile says the token expired, run `claude` once.
- **Codex** only writes its limits while a session is running, so the numbers are as fresh as your last Codex session.

## Debugging

`ai-usage.py` prints everything the widget shows as JSON. Pass provider names to limit it:

```sh
python3 ai-usage.py claude codex opencode
```

## Credits

Logos from [lobehub/lobe-icons](https://github.com/lobehub/lobe-icons) (MIT).
