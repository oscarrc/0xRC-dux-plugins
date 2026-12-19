# 0xRC Dux plugins

Plugins for [Dux Shell](https://github.com/duxlabs-dev/dux-shell). One folder per plugin.

| Plugin | ID | Type | What it does |
|---|---|---|---|
| [AI Usage](AIUsage) | `aiUsage` | Desktop widget | Plan usage for Claude Code, Codex and opencode, styled like the System Monitor widget |

## Install

This repo is a DMS plugin registry. In Settings → Plugins → Manage Registries, add:

- **Name:** `0xrc`
- **URL:** `https://github.com/oscarrc/0xRC-dux-plugins.git`

The plugins then show up in the plugin browser next to the official ones (or `dms plugins install <id>`).

## Adding a plugin

1. Put the plugin in its own folder at the repo root, with a `plugin.json`.
2. Add `plugins/<name>.json` pointing at it: same `id` and `name` as its `plugin.json`, `"repo": "https://github.com/oscarrc/0xRC-dux-plugins"`, `"path": "<folder>"`. Fields follow the [official registry schema](https://github.com/duxlabs-dev/dux-plugin-registry/blob/master/CONTRIBUTING.md).
3. Push. DMS pulls registries at most every 5 minutes; installed plugins update with `dms plugins update`.

## AIUsage

- **Claude**: weekly and 5h limits from Anthropic's OAuth usage endpoint, using the token Claude Code stores in `~/.claude/.credentials.json`. Responses are cached for 3 minutes in `~/.cache/ai-usage-claude.json`, and `retry-after` is respected on 429s. The token is never refreshed by the widget; run `claude` if it says the token expired.
- **Codex**: limits from the newest `~/.codex/sessions` log. Codex only writes them during a session, so the tile shows how old they are.
- **opencode**: tokens and cost from `~/.local/share/opencode/opencode.db` (read-only).

Needs `python3`. `AIUsage/ai-usage.py` prints the data as JSON and can be run on its own (`./AIUsage/ai-usage.py claude codex`).

Logos: [lobehub/lobe-icons](https://github.com/lobehub/lobe-icons) (MIT).
