#!/usr/bin/env python3
"""Sends a conversation's next question and streams the answer as JSON lines:
{"status": ...}, {"model": ...}, {"session": ...}, {"thinking": ...}, {"delta": ...},
{"done": true} or {"error": ...}.

usage: ask.py < request
       ask.py --models   prints {"models": [{"id", "name", "efforts"}], "efforts": [...]} for the
                         configured provider; "efforts" (top level) are the default model's
The request is one JSON line on stdin: {"messages": [{"role": "user"|"assistant",
"content": ...}, ...], "session": "..."}; the last message is the new question.
"session" is what an earlier answer's {"session": ...} said (the CLIs resume it).
Configuration comes from the environment (so the API key stays out of `ps`):
  SA_PROVIDER  lmstudio (default), openai, anthropic, or claude, codex, opencode
               (the installed CLIs, with their own logins)
  SA_BASE_URL  API base; empty for the provider's default
  SA_API_KEY   the key itself, $VAR to read an environment variable, or !command
  SA_MODEL     model id; LM Studio may leave it empty to use the loaded model
  SA_THINKING  "true" to ask Anthropic models for extended thinking
  SA_EFFORT    reasoning effort for Claude Code and Codex; empty for their default
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import urllib.error
import urllib.request

SYSTEM_PROMPT = "You answer questions typed into a desktop search bar. Be concise and use Markdown."
ANTHROPIC_VERSION = "2023-06-01"
MAX_TOKENS = 8192
THINKING_BUDGET = 4096


def emit(**ev):
    print(json.dumps(ev), flush=True)


def resolve_key(spec):
    spec = spec.strip()
    if spec.startswith("$"):
        return os.environ.get(spec[1:], "")
    if spec.startswith("!"):
        res = subprocess.run(spec[1:], shell=True, capture_output=True, text=True, timeout=30)
        if res.returncode != 0:
            raise RuntimeError(f"The API key command failed: {res.stderr.strip() or res.returncode}")
        return res.stdout.strip()
    return spec


def normalize(messages):
    """user/assistant turns, consecutive ones of a role merged (a question that got no
    answer is followed by another), starting with the user."""
    out = []
    for m in messages:
        role, text = m.get("role"), (m.get("content") or "").strip()
        if role not in ("user", "assistant") or not text:
            continue
        if out and out[-1]["role"] == role:
            out[-1]["content"] += "\n\n" + text
        else:
            out.append({"role": role, "content": text})
    while out and out[0]["role"] != "user":
        out.pop(0)
    return out


def transcript(messages):
    """A conversation as one prompt, for a CLI that can't resume it (e.g. the provider changed)."""
    *before, last = messages
    if not before:
        return last["content"]
    lines = [("User: " if m["role"] == "user" else "Assistant: ") + m["content"] for m in before]
    return "Our conversation so far:\n\n" + "\n\n".join(lines) + "\n\nNow: " + last["content"]


def post(url, body, headers):
    req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json", **headers})
    return urllib.request.urlopen(req, timeout=600)


def sse(resp):
    """The JSON payload of each `data:` line of a server-sent event stream."""
    for raw in resp:
        line = raw.decode(errors="replace").strip()
        if not line.startswith("data:"):
            continue
        data = line[5:].strip()
        if data == "[DONE]":
            return
        yield json.loads(data)


def error_message(err):
    return err.get("message") if isinstance(err, dict) else str(err)


# ---------------------------------------------------------------- OpenAI-compatible

def split_think(state, text):
    """Separates <think>…</think> from the answer for models that inline their reasoning.
    state is a one-item list: True while inside a think block. Returns (thinking, answer)."""
    thinking, answer = "", ""
    while text:
        tag = "</think>" if state[0] else "<think>"
        i = text.find(tag)
        part, text = (text, "") if i < 0 else (text[:i], text[i + len(tag):])
        if state[0]:
            thinking += part
        else:
            answer += part
        if i >= 0:
            state[0] = not state[0]
    return thinking, answer


def openai_stream(base, key, model, messages):
    headers = {"Authorization": f"Bearer {key}"} if key else {}
    body = {"model": model, "stream": True,
            "messages": [{"role": "system", "content": SYSTEM_PROMPT}] + messages}
    think = [False]
    with post(base.rstrip("/") + "/chat/completions", body, headers) as resp:
        for ev in sse(resp):
            if ev.get("error"):
                raise RuntimeError(error_message(ev["error"]))
            delta = (ev.get("choices") or [{}])[0].get("delta") or {}
            thinking, answer = split_think(think, delta.get("content") or "")
            # DeepSeek and LM Studio say reasoning_content, OpenRouter and Ollama reasoning.
            thinking += delta.get("reasoning_content") or delta.get("reasoning") or ""
            if thinking:
                yield {"thinking": thinking}
            if answer:
                yield {"delta": answer}


# ---------------------------------------------------------------- Anthropic-compatible

def anthropic_stream(base, key, model, messages, thinking):
    base = base.rstrip("/")
    if base.endswith("/v1"):
        base = base[:-3]
    headers = {"x-api-key": key, "anthropic-version": ANTHROPIC_VERSION}
    body = {"model": model, "max_tokens": MAX_TOKENS, "stream": True, "system": SYSTEM_PROMPT,
            "messages": messages}
    if thinking:
        body["thinking"] = {"type": "enabled", "budget_tokens": THINKING_BUDGET}
    with post(base + "/v1/messages", body, headers) as resp:
        for ev in sse(resp):
            if ev.get("type") == "error":
                raise RuntimeError(error_message(ev.get("error")))
            if ev.get("type") != "content_block_delta":
                continue
            delta = ev.get("delta") or {}
            if delta.get("type") == "thinking_delta" and delta.get("thinking"):
                yield {"thinking": delta["thinking"]}
            elif delta.get("type") == "text_delta" and delta.get("text"):
                yield {"delta": delta["text"]}


# ---------------------------------------------------------------- LM Studio

def lms_path():
    # LM Studio installs its CLI here whether it came as a package or an AppImage.
    path = os.path.expanduser("~/.lmstudio/bin/lms")
    return path if os.access(path, os.X_OK) else shutil.which("lms")


def server_port(lms):
    """Port of the running server, starting it (and LM Studio's service) if needed."""
    def status():
        out = subprocess.run([lms, "server", "status", "--json"], capture_output=True, text=True, timeout=60).stdout
        try:
            return json.loads(out.strip().splitlines()[-1])
        except (ValueError, IndexError):
            return {}
    st = status()
    if not st.get("running"):
        emit(status="Starting LM Studio server…")
        subprocess.run([lms, "server", "start"], capture_output=True, timeout=120)
        st = status()
    if not st.get("running"):
        raise RuntimeError("LM Studio's server didn't start; open LM Studio once and try again")
    return st.get("port", 1234)


def pick_model(models, wanted):
    """`wanted` if set, else the first loaded chat model."""
    if wanted:
        return wanted
    for m in models:
        if m.get("state") == "loaded" and m.get("type") in ("llm", "vlm"):
            return m["id"]
    return None


def lmstudio_setup(base, wanted):
    """Starts the server and loads the model if needed. Returns (OpenAI base URL, model)."""
    if not base:
        lms = lms_path()
        if not lms:
            raise RuntimeError("LM Studio's lms command wasn't found; open LM Studio once to install it")
        base = f"http://127.0.0.1:{server_port(lms)}"
    else:
        lms = lms_path()
    base = base.rstrip("/").removesuffix("/v1")
    with urllib.request.urlopen(base + "/api/v0/models", timeout=30) as resp:
        models = json.load(resp).get("data", [])
    model = pick_model(models, wanted)
    if not model:
        raise RuntimeError("No model is loaded; load one in LM Studio or set a model in the plugin settings")
    if lms and not any(m.get("id") == model and m.get("state") == "loaded" for m in models):
        # Loaded explicitly, it stays loaded; LM Studio's on-demand loading would unload it when idle.
        emit(status=f"Loading {model.split('/')[-1]}…")
        res = subprocess.run([lms, "load", model, "-y"], capture_output=True, text=True, timeout=900)
        if res.returncode != 0:
            out = (res.stderr or res.stdout).strip().splitlines()
            raise RuntimeError(f"Couldn't load {model}" + (f": {out[-1]}" if out else ""))
    return base + "/v1", model


# ---------------------------------------------------------------- installed CLIs

CLI_DIRS = ["~/.local/bin", "~/.opencode/bin", "~/.claude/local", "~/.npm-global/bin", "~/.bun/bin",
            "~/.local/share/pnpm/bin", "~/.cargo/bin", "/usr/local/bin", "/usr/bin"]


def find_cli(name):
    """The shell's PATH often lacks ~/.local/bin and friends, where these install themselves."""
    found = shutil.which(name)
    for d in CLI_DIRS:
        if found:
            break
        path = os.path.join(os.path.expanduser(d), name)
        found = path if os.access(path, os.X_OK) else None
    if not found:
        raise RuntimeError(f"{name} isn't installed (or not in a usual place)")
    return found


CLAUDE_EFFORTS = ["low", "medium", "high", "xhigh", "max"]


def cli_command(provider, model, prompt, session, effort=""):
    """No tools and an empty working directory: these are coding agents, here they only answer.
    With `session`, the CLI continues that conversation and `prompt` is just the new question."""
    model_args = (["-m" if provider == "codex" else "--model", model] if model else [])
    if provider == "claude":
        return [find_cli("claude"), "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                "--tools", "", "--strict-mcp-config",
                "--setting-sources", "",  # skips the user's hooks and plugins; the login still works
                "--system-prompt", SYSTEM_PROMPT, *model_args, *(["--effort", effort] if effort else []),
                *(["--resume", session] if session else []), "--", prompt]
    if provider == "codex":
        # `exec resume` takes no --sandbox; the config override does the same.
        return [find_cli("codex"), "exec", "--json", "--skip-git-repo-check", "-c", 'sandbox_mode="read-only"',
                *(["-c", f'model_reasoning_effort="{effort}"'] if effort else []), *model_args, *(["resume", session] if session else []), "--", prompt]
    return [find_cli("opencode"), "run", "--format", "json", "--agent", "plan", "--thinking",
            "--title", "Search Assistant", *model_args, *(["--session", session] if session else []), prompt]


def cli_events(provider, line):
    """Our events for one JSON line of a CLI's output; raises on its errors."""
    try:
        ev = json.loads(line)
    except ValueError:
        return
    t = ev.get("type")
    if provider == "claude":
        if t == "system" and ev.get("subtype") == "init":
            if ev.get("model"):
                yield {"model": ev["model"]}
            if ev.get("session_id"):
                yield {"session": ev["session_id"]}
        elif t == "stream_event":
            e = ev.get("event") or {}
            d = e.get("delta") or {}
            if e.get("type") == "content_block_delta" and d.get("type") == "thinking_delta":
                yield {"thinking": d.get("thinking") or ""}  # often empty: the text is redacted
            elif e.get("type") == "content_block_delta" and d.get("type") == "text_delta" and d.get("text"):
                yield {"delta": d["text"]}
        elif t == "result" and ev.get("is_error"):
            raise RuntimeError(ev.get("result") or "Claude Code failed")
    elif provider == "codex":
        item = ev.get("item") or {}
        if t == "thread.started" and ev.get("thread_id"):
            yield {"session": ev["thread_id"]}
        if t == "error":
            raise RuntimeError(ev.get("message") or "Codex failed")
        if t == "turn.failed":
            raise RuntimeError(error_message(ev.get("error")) or "Codex failed")
        if t == "item.completed" and item.get("type") == "reasoning" and item.get("text"):
            yield {"thinking": item["text"] + "\n"}
        elif t == "item.completed" and item.get("type") == "agent_message" and item.get("text"):
            yield {"delta": item["text"]}
    else:
        part = ev.get("part") or {}
        if t == "step_start" and ev.get("sessionID"):
            yield {"session": ev["sessionID"]}
        if t == "error":
            err = ev.get("error") or {}
            raise RuntimeError(err.get("message") or (err.get("data") or {}).get("message") or "opencode failed")
        if part.get("type") == "reasoning" and part.get("text"):
            yield {"thinking": part["text"] + "\n"}
        elif t == "text" and part.get("text"):
            yield {"delta": part["text"]}


def cli_stream(provider, model, prompt, session, effort=""):
    workdir = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp", "search-assistant")
    os.makedirs(workdir, exist_ok=True)
    proc = subprocess.Popen(cli_command(provider, model, prompt, session, effort), cwd=workdir, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    answered = False
    try:
        for line in proc.stdout:
            for ev in cli_events(provider, line):
                # Codex and opencode send each step's text whole: keep steps apart as paragraphs.
                if answered and "delta" in ev and provider != "claude":
                    ev = {"delta": "\n\n" + ev["delta"]}
                answered = answered or "delta" in ev
                yield ev
        proc.wait()
        if proc.returncode and not answered:
            err = proc.stderr.read().strip().splitlines()
            raise RuntimeError(f"{provider} exited with {proc.returncode}" + (f": {err[-1]}" if err else ""))
    finally:
        if proc.poll() is None:  # stopped from the launcher: don't leave the CLI running
            proc.terminate()


DEFAULT_BASE = {"openai": "https://api.openai.com/v1", "anthropic": "https://api.anthropic.com"}


def get_json(url, headers=None):
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers or {}), timeout=30) as resp:
        return json.load(resp)


def list_models(provider, base, key):
    """[{"id", "name"}] the provider offers, for the launcher's model picker."""
    if provider == "lmstudio" and not base:
        lms = lms_path()
        if not lms:
            raise RuntimeError("LM Studio's lms command wasn't found")
        out = subprocess.run([lms, "ls", "--json"], capture_output=True, text=True, timeout=60).stdout
        return [{"id": m["modelKey"], "name": m.get("displayName") or m["modelKey"]}
                for m in json.loads(out) if m.get("type") in ("llm", "vlm")]
    if provider == "lmstudio":
        data = get_json(base.rstrip("/").removesuffix("/v1") + "/api/v0/models").get("data", [])
        return [{"id": m["id"], "name": m["id"]} for m in data if m.get("type") in ("llm", "vlm")]
    if provider == "openai":
        data = get_json((base or DEFAULT_BASE["openai"]).rstrip("/") + "/models",
                        {"Authorization": f"Bearer {key}"} if key else {}).get("data", [])
        return [{"id": m["id"], "name": m["id"]} for m in sorted(data, key=lambda m: m["id"])]
    if provider == "anthropic":
        root = (base or DEFAULT_BASE["anthropic"]).rstrip("/").removesuffix("/v1")
        data = get_json(root + "/v1/models?limit=100",
                        {"x-api-key": key, "anthropic-version": ANTHROPIC_VERSION}).get("data", [])
        return [{"id": m["id"], "name": m.get("display_name") or m["id"]} for m in data]
    if provider == "claude":
        return [{"id": a, "name": a.capitalize(), "efforts": CLAUDE_EFFORTS} for a in ("opus", "sonnet", "haiku")]
    if provider == "codex":
        out = subprocess.run([find_cli("codex"), "debug", "models"], capture_output=True, text=True, timeout=60).stdout
        listed = sorted((m for m in json.loads(out).get("models", []) if m.get("visibility") == "list"),
                        key=lambda m: m.get("priority", 99))  # the first is Codex's default
        return [{"id": m["slug"], "name": m.get("display_name") or m["slug"],
                 # ultra delegates to sub-agents and persistent works for hours: not for a search bar
                 "efforts": [lvl["effort"] for lvl in m.get("supported_reasoning_levels") or []
                             if lvl["effort"] not in ("ultra", "persistent")]} for m in listed]
    if provider == "opencode":
        out = subprocess.run([find_cli("opencode"), "models"], capture_output=True, text=True, timeout=60).stdout
        return [{"id": line.strip(), "name": line.strip()} for line in out.splitlines() if "/" in line]
    raise RuntimeError(f"Unknown provider {provider}")


def main():
    if sys.argv[1:] == ["--models"]:
        env = os.environ.get
        key = resolve_key(env("SA_API_KEY") or "") if env("SA_PROVIDER") in ("openai", "anthropic") else ""
        models = list_models(env("SA_PROVIDER") or "lmstudio", (env("SA_BASE_URL") or "").strip(), key)
        emit(models=models, efforts=models[0].get("efforts", []) if models else [])
        return
    req = json.loads(sys.stdin.readline() or "{}")
    messages = normalize(req.get("messages") or [])
    if not messages or messages[-1]["role"] != "user":
        raise RuntimeError("Nothing to ask")
    session = (req.get("session") or "").strip()
    env = os.environ.get
    provider = env("SA_PROVIDER") or "lmstudio"
    base = (env("SA_BASE_URL") or "").strip()
    model = (env("SA_MODEL") or "").strip()
    if provider == "lmstudio":
        base, model = lmstudio_setup(base, model)
        events = openai_stream(base, "", model, messages)
    elif provider in ("claude", "codex", "opencode"):
        # The CLI names the model itself (Claude Code), or uses its own default.
        if model:
            emit(model=model)
        prompt = messages[-1]["content"] if session else transcript(messages)
        for ev in cli_stream(provider, model, prompt, session, (env("SA_EFFORT") or "").strip()):
            emit(**ev)
        emit(done=True)
        return
    elif provider in DEFAULT_BASE:
        key = resolve_key(env("SA_API_KEY") or "")
        if not model:
            raise RuntimeError("Set a model in the plugin settings")
        if provider == "anthropic" and not key:
            raise RuntimeError("Set an API key in the plugin settings")
        base = base or DEFAULT_BASE[provider]
        events = (anthropic_stream(base, key, model, messages, env("SA_THINKING") == "true")
                  if provider == "anthropic" else openai_stream(base, key, model, messages))
    else:
        raise RuntimeError(f"Unknown provider {provider}")
    emit(model=model)
    for ev in events:
        emit(**ev)
    emit(done=True)


if __name__ == "__main__":
    # Stopping from the launcher sends SIGTERM; exiting this way runs the cleanup that stops a CLI.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        main()
    except urllib.error.HTTPError as e:
        try:
            msg = error_message(json.load(e).get("error"))
        except Exception:
            msg = None
        emit(error=msg or f"The server answered {e.code} {e.reason}")
    except urllib.error.URLError as e:
        emit(error=f"Couldn't reach the server: {e.reason}")
    except Exception as e:
        emit(error=str(e) or type(e).__name__)
