#!/usr/bin/env python3
"""python3 SearchAssistant/test/test_ask.py"""
import http.server
import json
import os
import sys
import threading

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import ask  # noqa: E402


def fake_server(path, check, payloads):
    """Serves `payloads` as an SSE stream on POST `path`, after check(headers, body)."""
    class H(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            assert self.path == path, self.path
            check(self.headers, json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for p in payloads:
                self.wfile.write(p.encode() if isinstance(p, str) else f"event: x\ndata: {json.dumps(p)}\n\n".encode())

        def log_message(self, *a):
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_port}"


CONVO = [{"role": "user", "content": "hi"}, {"role": "assistant", "content": "hello"},
         {"role": "user", "content": "q?"}]


def test_normalize():
    msgs = [{"role": "assistant", "content": "stray"}, {"role": "user", "content": "a"},
            {"role": "user", "content": "b "}, {"role": "error", "content": "boom"},
            {"role": "assistant", "content": ""}, {"role": "assistant", "content": "c"}]
    assert ask.normalize(msgs) == [{"role": "user", "content": "a\n\nb"}, {"role": "assistant", "content": "c"}]


def test_transcript():
    assert ask.transcript(CONVO[-1:]) == "q?"
    t = ask.transcript(CONVO)
    assert "User: hi" in t and "Assistant: hello" in t and t.endswith("Now: q?")


def test_cli_command_resume():
    real, ask.find_cli = ask.find_cli, lambda name: name  # don't need them installed for this
    try:
        _check_cli_commands()
    finally:
        ask.find_cli = real


def _check_cli_commands():
    claude = ask.cli_command("claude", "", "q?", "abc")
    assert claude[-4:] == ["--resume", "abc", "--", "q?"] and "--tools" in claude
    codex = ask.cli_command("codex", "m", "q?", "t1")
    assert codex[-4:] == ["resume", "t1", "--", "q?"] and 'sandbox_mode="read-only"' in codex
    assert ask.cli_command("codex", "", "q?", "")[-2:] == ["--", "q?"]
    assert ask.cli_command("opencode", "", "q?", "ses")[-3:] == ["--session", "ses", "q?"]
    claude = ask.cli_command("claude", "", "q?", "", "high")
    assert claude[claude.index("--effort") + 1] == "high"
    assert 'model_reasoning_effort="low"' in ask.cli_command("codex", "", "q?", "", "low")
    assert "--effort" not in ask.cli_command("claude", "", "q?", "")


def test_list_models():
    levels = [{"effort": e} for e in ("low", "high", "ultra", "persistent")]
    outputs = {"codex": json.dumps({"models": [{"slug": "b", "visibility": "list", "priority": 2},
                                               {"slug": "a", "display_name": "A", "visibility": "list", "priority": 1,
                                                "supported_reasoning_levels": levels},
                                               {"slug": "h", "visibility": "hide"}]}),
               "opencode": "lmstudio/x\nanthropic/claude-sonnet-5-5\n\nnoise\n"}

    class Done:
        def __init__(self, out):
            self.stdout = out
    real_run, real_find = ask.subprocess.run, ask.find_cli
    ask.find_cli = lambda name: name
    ask.subprocess.run = lambda cmd, **kw: Done(outputs[cmd[0]])
    try:
        assert ask.list_models("codex", "", "") == [{"id": "a", "name": "A", "efforts": ["low", "high"]},
                                                    {"id": "b", "name": "b", "efforts": []}]
        assert [m["id"] for m in ask.list_models("opencode", "", "")] == ["lmstudio/x", "anthropic/claude-sonnet-5-5"]
        assert [m["id"] for m in ask.list_models("claude", "", "")] == ["opus", "sonnet", "haiku"]
    finally:
        ask.subprocess.run, ask.find_cli = real_run, real_find


def test_pick_model():
    models = [{"id": "emb", "type": "embeddings", "state": "loaded"},
              {"id": "big", "type": "llm", "state": "not-loaded"},
              {"id": "gemma", "type": "vlm", "state": "loaded"}]
    assert ask.pick_model(models, "") == "gemma"
    assert ask.pick_model(models, "big") == "big"
    assert ask.pick_model(models[:2], "") is None


def test_split_think():
    st = [False]
    # Tags split across chunks the way a stream delivers them.
    out = [ask.split_think(st, c) for c in ["<think>hmm", " ok</think>Hel", "lo"]]
    assert out == [("hmm", ""), (" ok", "Hel"), ("", "lo")] and st == [False]


def test_resolve_key():
    os.environ["SA_TEST_KEY"] = "from-env"
    assert ask.resolve_key(" sk-123 ") == "sk-123"
    assert ask.resolve_key("$SA_TEST_KEY") == "from-env"
    assert ask.resolve_key("!echo from-cmd") == "from-cmd"


def test_openai_stream():
    def check(headers, body):
        assert headers["Authorization"] == "Bearer k"
        assert body["model"] == "m" and body["stream"]
        assert [m["role"] for m in body["messages"]] == ["system", "user", "assistant", "user"]
    chunks = [{"choices": [{"delta": {"reasoning_content": "let me see"}}]},
              {"choices": [{"delta": {"content": "Hi "}}]},
              {"choices": [{"delta": {"content": "there"}}]}, "data: [DONE]\n\n"]
    srv, url = fake_server("/v1/chat/completions", check, chunks)
    evs = list(ask.openai_stream(url + "/v1/", "k", "m", CONVO))
    srv.shutdown()
    assert evs == [{"thinking": "let me see"}, {"delta": "Hi "}, {"delta": "there"}], evs


def test_anthropic_stream():
    def check(headers, body):
        assert headers["x-api-key"] == "k" and headers["anthropic-version"] == ask.ANTHROPIC_VERSION
        assert body["model"] == "claude" and body["thinking"]["type"] == "enabled"
        assert body["system"] and body["messages"] == CONVO
        assert body["max_tokens"] > body["thinking"]["budget_tokens"]
    events = [{"type": "message_start", "message": {}},
              {"type": "content_block_delta", "index": 0, "delta": {"type": "thinking_delta", "thinking": "hmm"}},
              {"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "x"}},
              {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "Hello"}},
              {"type": "message_stop"}]
    srv, url = fake_server("/v1/messages", check, events)
    evs = list(ask.anthropic_stream(url + "/v1", "k", "claude", CONVO, True))  # a /v1 suffix is tolerated
    srv.shutdown()
    assert evs == [{"thinking": "hmm"}, {"delta": "Hello"}], evs


def test_anthropic_error_event():
    srv, url = fake_server("/v1/messages", lambda h, b: None,
                           [{"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}])
    try:
        list(ask.anthropic_stream(url, "k", "claude", CONVO, False))
        raise AssertionError("no error raised")
    except RuntimeError as e:
        assert str(e) == "Overloaded"
    finally:
        srv.shutdown()


def cli(provider, *events):
    out = []
    for e in events:
        out += list(ask.cli_events(provider, json.dumps(e)))
    return out


def test_cli_events():
    # Shapes recorded from Claude Code 2.1, codex-cli 0.177 and opencode 2.4.
    assert cli("claude",
               {"type": "system", "subtype": "hook_started"},
               {"type": "system", "subtype": "init", "model": "claude-opus-5-5", "session_id": "s1"},
               {"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "thinking_delta", "thinking": ""}}},
               {"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "Hi"}}},
               {"type": "result", "subtype": "success", "is_error": False, "result": "Hi"}) == [
        {"model": "claude-opus-5-5"}, {"session": "s1"}, {"thinking": ""}, {"delta": "Hi"}]
    assert cli("codex",
               {"type": "thread.started", "thread_id": "t1"},
               {"type": "item.completed", "item": {"type": "error", "message": "just a warning"}},
               {"type": "item.completed", "item": {"type": "reasoning", "text": "hmm"}},
               {"type": "item.completed", "item": {"type": "agent_message", "text": "Hi"}}) == [
        {"session": "t1"}, {"thinking": "hmm\n"}, {"delta": "Hi"}]
    assert cli("opencode",
               {"type": "step_start", "sessionID": "ses1", "part": {"type": "step-start"}},
               {"type": "reasoning", "part": {"type": "reasoning", "text": "hmm"}},
               {"type": "text", "part": {"type": "text", "text": "391"}}) == [
        {"session": "ses1"}, {"thinking": "hmm\n"}, {"delta": "391"}]
    for provider, err in [("claude", {"type": "result", "is_error": True, "result": "boom"}),
                          ("codex", {"type": "turn.failed", "error": {"message": "boom"}}),
                          ("opencode", {"type": "error", "error": {"message": "boom"}})]:
        try:
            cli(provider, err)
            raise AssertionError(provider)
        except RuntimeError as e:
            assert str(e) == "boom", (provider, e)


def test_cli_stream_steps():
    lines = [{"type": "item.completed", "item": {"type": "agent_message", "text": "Let me check."}},
             {"type": "item.completed", "item": {"type": "agent_message", "text": "It's 42."}}]
    script = "".join(f"print({json.dumps(json.dumps(l))})\n" for l in lines)
    real, ask.cli_command = ask.cli_command, lambda *a: [sys.executable, "-c", script]
    try:
        deltas = [e["delta"] for e in ask.cli_stream("codex", "", "q?", "") if "delta" in e]
    finally:
        ask.cli_command = real
    assert "".join(deltas) == "Let me check.\n\nIt's 42.", deltas


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
