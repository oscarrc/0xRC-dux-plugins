#!/usr/bin/env python3
"""Print AI plan usage for Claude Code, Codex and opencode as one JSON object."""
import glob, json, os, sqlite3, sys, time, urllib.request
from datetime import datetime

HOME = os.path.expanduser("~")
CACHE = os.path.join(os.environ.get("XDG_CACHE_HOME", f"{HOME}/.cache"), "ai-usage-claude.json")
CACHE_SECONDS = 180  # every widget instance (one per screen) calls this; keep the endpoint from rate limiting us
WINDOWS = {300: "5h", 10080: "Week"}


def claude():
    try:
        with open(f"{HOME}/.claude/.credentials.json") as f:
            oauth = json.load(f)["claudeAiOauth"]
    except Exception:
        return None
    out = {"name": "Claude", "plan": oauth.get("subscriptionType") or "", "bars": []}
    # shortcut: we never refresh the token (that would rotate Claude Code's refresh token); running `claude` refreshes it.
    if oauth.get("expiresAt", 0) / 1000 < time.time():
        out["error"] = "token expired, run claude"
        return out
    req = urllib.request.Request(
        "https://api.anthropic.com/api/oauth/usage",
        headers={"Authorization": f"Bearer {oauth['accessToken']}", "anthropic-beta": "oauth-2025-04-20"},
    )
    try:
        with open(CACHE) as f:
            cached = json.load(f)
    except Exception:
        cached = None
    cached = cached or {"fetched": 0, "data": None}
    now = time.time()
    data = cached["data"]
    if now - cached["fetched"] >= CACHE_SECONDS and now >= cached.get("retryAt", 0):
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                data = json.load(r)
            cached = {"fetched": now, "data": data}
        except Exception as e:
            code = getattr(e, "code", None)
            wait = int(e.headers.get("retry-after") or 60) if code == 429 else 60
            cached["retryAt"] = now + wait
            out["error"] = f"fetch failed: {code or type(e).__name__}"
        os.makedirs(os.path.dirname(CACHE), exist_ok=True)
        with open(CACHE + ".tmp", "w") as f:
            json.dump(cached, f)
        os.replace(CACHE + ".tmp", CACHE)
    if data is None:
        out.setdefault("error", "waiting for rate limit")
        return out
    out.pop("error", None)
    if now - cached["fetched"] >= CACHE_SECONDS:
        out["asOf"] = cached["fetched"]  # last good numbers, flagged with their age
    for key, label in (("five_hour", "5h"), ("seven_day", "Week"), ("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")):
        w = data.get(key)
        if w and w.get("utilization") is not None:
            resets = datetime.fromisoformat(w["resets_at"]).timestamp() if w.get("resets_at") else 0
            out["bars"].append({"label": label, "pct": w["utilization"], "resets": resets})
    return out


def codex():
    files = glob.glob(f"{HOME}/.codex/sessions/*/*/*/*.jsonl")
    if not files:
        return None
    out = {"name": "Codex", "plan": "", "bars": []}
    # Codex only writes limits during a session; scan newest files until one has them.
    for path in sorted(files, key=os.path.getmtime, reverse=True)[:10]:
        last = None
        with open(path, errors="ignore") as f:
            for line in f:
                if '"rate_limits"' in line:
                    last = line
        if not last:
            continue
        ev = json.loads(last)
        rl = ev["payload"]["rate_limits"]
        out["plan"] = rl.get("plan_type") or ""
        out["asOf"] = datetime.fromisoformat(ev["timestamp"].replace("Z", "+00:00")).timestamp()
        for slot in ("primary", "secondary"):
            w = rl.get(slot)
            if not w:
                continue
            mins = w.get("window_minutes") or 0
            label = WINDOWS.get(mins, f"{mins // 60}h")
            expired = w.get("resets_at") and w["resets_at"] < time.time()
            out["bars"].append({"label": label, "pct": 0 if expired else w["used_percent"], "resets": w.get("resets_at") or 0})
        return out
    out["error"] = "no recent session"
    return out


def opencode():
    db = f"{HOME}/.local/share/opencode/opencode.db"
    if not os.path.exists(db):
        return None
    out = {"name": "opencode", "plan": "", "stats": []}
    q = """select count(*), coalesce(sum(json_extract(data,'$.tokens.total')),0), coalesce(sum(json_extract(data,'$.cost')),0)
           from message where json_extract(data,'$.role')='assistant' and time_created > ?"""
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=2)
        midnight = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
        for label, since in (("Today", midnight), ("7 days", time.time() - 7 * 86400)):
            n, tok, cost = con.execute(q, (int(since * 1000),)).fetchone()
            out["stats"].append({"label": label, "messages": n, "tokens": tok, "cost": cost})
        con.close()
    except Exception as e:
        out["error"] = f"db: {type(e).__name__}"
    return out


if __name__ == "__main__":
    want = set(sys.argv[1:]) or {"claude", "codex", "opencode"}
    providers = [p for name, fn in (("claude", claude), ("codex", codex), ("opencode", opencode)) if name in want for p in [fn()] if p]
    print(json.dumps({"updated": time.time(), "providers": providers}))
