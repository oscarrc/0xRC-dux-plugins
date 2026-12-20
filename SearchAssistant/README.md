# Search Assistant

Ask an AI from the DMS launcher: your local [LM Studio](https://lmstudio.ai) models, any OpenAI-compatible API (OpenAI, OpenRouter, Groq, Ollama, llama.cpp…), an Anthropic-compatible one, or the Claude Code, Codex or opencode CLI you already have installed and signed in. Type `$` and a question, press Enter, and the reply streams into a conversation card right in the search results: your messages on the right, replies in Markdown with code blocks in their own box. While a model reasons, its reasoning scrolls by one line at a time.

![Search Assistant in the launcher](assets/screenshot.png)

- **Enter** sends; the search field goes back to `$`, ready for a follow-up in the same conversation.
- **Enter** while it's answering stops it (what was written so far is kept).
- **Copy** under a reply, or the icon on a code block, copies it.
- The chips at the bottom right switch provider, model and, for Claude Code and Codex, reasoning effort on the spot (saved to the settings). Codex's `ultra` and `persistent` efforts are left out: they delegate or keep working for hours. The model list comes from the provider: LM Studio's downloaded models, the API's `/models`, Codex's and opencode's model lists, Claude Code's aliases.
- **New chat** starts over. Otherwise the conversation stays, even after closing the launcher, until DMS restarts.

## Install

Needs `python3`. For LM Studio (the package or the AppImage), open it once so its `lms` command is installed in `~/.lmstudio/bin`; if the local server isn't running, the plugin starts it.

The conversation shows in the Spotlight launcher's **All** mode, the only one where DMS draws plugin cards. In another mode, `$` offers a row that switches to All.

## Settings

- **Trigger**: what to type before the question. Default `$`.
- **Provider**: LM Studio, OpenAI-compatible, Anthropic-compatible, Claude Code, Codex or opencode.
- **Base URL**: empty for LM Studio on this computer, `https://api.openai.com/v1` or `https://api.anthropic.com`. For other services, their API address (OpenAI-compatible ones include the `/v1`).
- **API key**: the key itself (stored in plain text in `plugin_settings.json`), `$NAME` to read an environment variable, or `!command` to use what a command prints, e.g. `!secret-tool lookup service openai` or `!pass show openai`. It reaches the helper through its environment, never its command line. Environment variables are the shell's (DMS's), not your terminal's.
- **Model**: for LM Studio a model key such as `google/gemma-4-31b-qat`; if it isn't loaded, the plugin loads it once and it stays loaded until you unload it. Empty asks whichever chat model is loaded. Other providers need the model id.
- **Extended thinking** (Anthropic): lets the model reason first.

### Claude Code, Codex and opencode

These use the installed CLI with its own login and plan, so no API key is needed. They're coding agents, so here they run with no tools, in an empty working directory, and without saving sessions where the CLI allows it:

- **Claude Code**: `claude -p` with no tools, no MCP servers, and without your settings, hooks and plugins (so a hook can't change how it answers), plus a short system prompt for search-bar answers. Sessions are kept so follow-ups can resume them. Its reasoning is redacted, so the card shows just "Thinking…".
- **Codex**: `codex exec` in a read-only sandbox. The answer appears all at once when it's done (Codex doesn't stream text in this mode); reasoning summaries scroll by meanwhile.
- **opencode**: `opencode run` with the read-only `plan` agent. Each question shows up as a session titled "Search Assistant" in opencode.

They're found on DMS's PATH or in the usual install places (`~/.local/bin`, `~/.opencode/bin`, `~/.bun/bin`…). Answers come slower than a direct API, since each question starts the CLI.

## How it works

`ask.py` asks one question and prints one JSON line per event for the launcher card. LM Studio goes through its OpenAI-compatible endpoint after `lms` starts the server and loads the model. Reasoning is read from `reasoning_content`/`reasoning` fields, inline `<think>` tags, or Anthropic's thinking blocks.

APIs get the whole conversation with each message. Claude Code, Codex and opencode resume their own session (`--resume`, `exec resume`, `--session`); if the provider changed mid-conversation, they get the conversation so far as text instead.

## Development

```sh
python3 SearchAssistant/test/test_ask.py
```
