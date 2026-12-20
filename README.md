# 0xRC Dux plugins

Plugins for [Dux Shell](https://github.com/duxlabs-dev/dux-shell). One folder per plugin.

| Plugin | ID | Type | What it does |
|---|---|---|---|
| [AI Usage](AIUsage) | `aiUsage` | Desktop widget | Plan usage for Claude Code, Codex and opencode, styled like the System Monitor widget |
| [Docker Control](DockerControl) | `dockerControl` | Bar widget | Docker manager: live container usage, start/stop/logs/shell, cleanup of containers, images and volumes |
| [Quick Share](QuickShare) | `quickShare` | Bar widget | Send and receive files, links and text with Android phones over Quick Share |
| [Search Assistant](SearchAssistant) | `searchAssistant` | Launcher | Ask LM Studio, OpenAI- or Anthropic-compatible APIs, or the Claude Code, Codex and opencode CLIs from the launcher with `$` |

## Install

This repo is a DMS plugin registry. In Settings → Plugins → Manage Registries, add:

- **Name:** `0xrc`
- **URL:** `https://github.com/oscarrc/0xRC-dux-plugins.git`

The plugins then show up in the plugin browser next to the official ones (or `dms plugins install <id>`).

## Adding a plugin

1. Put the plugin in its own folder at the repo root, with a `plugin.json`.
2. Add `plugins/<name>.json` pointing at it: same `id` and `name` as its `plugin.json`, `"repo": "https://github.com/oscarrc/0xRC-dux-plugins"`, `"path": "<folder>"`. Fields follow the [official registry schema](https://github.com/duxlabs-dev/dux-plugin-registry/blob/master/CONTRIBUTING.md).
3. Push. DMS pulls registries at most every 5 minutes; installed plugins update with `dms plugins update`.

Each plugin folder has its own README with details.
