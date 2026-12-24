#!/usr/bin/env python3
"""
Lays out a demo Loopyard: a made-up home folder with projects in it, two
accounts whose tokens are not real, and the agents of demo/scenes.py.
Usage: seed.py DIR   (DIR/home is the made-up home, DIR/state is --home)
"""
import random
import hashlib
import json
import os
import secrets
import sys
import time

from scenes import DEMO_ACCOUNTS

root = os.path.abspath(sys.argv[1])
home, state = os.path.join(root, "home"), os.path.join(root, "state")
now = int(time.time() * 1000)

#          id            name            group   folder              account       model
AGENTS = [("agcheckout1", "checkout-fix", "Shop", "~/code/storefront", "acctwork01", "opus"),
          ("agdocs00001", "api-docs", "Shop", "~/code/docs", "acctwork01", None),
          ("agios000001", "ios-app", "Shop", "~/code/ios", "acctpers01", None),
          ("aginfra0001", "pg-upgrade", "Ops", "~/code/infra", "acctwork01", "opus"),
          ("agflaky0001", "flaky-tests", "Ops", "~/code/flaky", "acctpers01", None),
          ("agbilling01", "billing", "Ops", "~/code/billing", "acctwork01", None)]

for _, _, _, folder, _, _ in AGENTS:
    os.makedirs(os.path.join(home, folder[2:]), exist_ok=True)

site = os.path.join(home, "code/docs/site")
os.makedirs(site, exist_ok=True)
open(os.path.join(site, "index.html"), "w").write("""<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Storefront API</title>
<style>body{font:16px/1.6 -apple-system,system-ui,sans-serif;max-width:44rem;margin:3rem auto;padding:0 1.25rem;color:#1c1b22}
h1{font-size:2rem}code{background:#f1eff7;padding:.1rem .35rem;border-radius:4px}
h2{margin-top:2.5rem;font-size:1.1rem}.verb{color:#6d3ae6;font-weight:600}</style>
<h1>Storefront API</h1><p>Version 4.2. Everything a client needs to list products, build a cart and place an order.</p>
<h2><span class="verb">POST</span> <code>/orders</code></h2><p>Places an order from a cart. Send an <code>Idempotency-Key</code> header: the same key twice places one order.</p>
<h2><span class="verb">GET</span> <code>/orders/:id</code></h2><p>One order, with its lines, its shipments and its refund history.</p>
<h2><span class="verb">GET</span> <code>/products</code></h2><p>Products, twenty to a page. Filter with <code>?q=</code> and <code>?category=</code>.</p>
""")

os.makedirs(os.path.join(state, "accounts"), exist_ok=True)
for id, name, token, _ in DEMO_ACCOUNTS:
    # Its tokens are not real, so it counts as checked and working, and is not
    # asked again for a long while (a real check would say sign-in refused).
    json.dump({"id": id, "name": name, "created_at": now, "limits": {}, "limits_at": None,
               "login": None, "signed_at": None,
               "check": {"ok": True, "at": now + 10 * 365 * 86400 * 1000}},
              open(os.path.join(state, "accounts", id + ".json"), "w"))
    path = os.path.join(state, "accounts", id + ".token")
    open(path, "w").write(token)
    os.chmod(path, 0o600)

# Loopyard runs the Claude Code it keeps itself, at the version named for
# every machine: that is the stand-in, pinned, so none is fetched.
VERSION = "2.1.329"
json.dump({"agent_versions": {"claude": {"pin": VERSION, "good": [VERSION]}}},
          open(os.path.join(state, "settings.json"), "w"))
kept = os.path.join(home, ".local/share/loopyard-tools/claude", VERSION)
os.makedirs(kept, exist_ok=True)
stand_in = os.path.join(os.path.dirname(os.path.realpath(__file__)), "claude")
open(os.path.join(kept, "claude"), "w").write(
    "#!/bin/sh\nexec /usr/bin/python3 '%s' \"$@\"\n" % stand_in)
os.chmod(os.path.join(kept, "claude"), 0o755)

# This computer, under a made-up name rather than the one it really has.
os.makedirs(os.path.join(state, "machines"), exist_ok=True)
token = secrets.token_urlsafe(32)
json.dump({"id": "local", "local": True, "name": "Mac Studio", "created_at": now,
           "token_hash": hashlib.sha256(token.encode()).hexdigest()},
          open(os.path.join(state, "machines", "local.json"), "w"))
path = os.path.join(state, "machines", "local.token")
open(path, "w").write(token)
os.chmod(path, 0o600)

for i, (id, name, group, folder, account, model) in enumerate(AGENTS):
    os.makedirs(os.path.join(state, "agents", id), exist_ok=True)
    json.dump({"id": id, "name": name, "group": group, "session_id": None,
               "created_at": now + i, "machine_id": "local", "archived": False, "watch": [],
               "folder": folder, "account_id": account, "model": model, "incarnation": 0},
              open(os.path.join(state, "agents", id, "agent.json"), "w"))

# A week of work before today's conversations, so the charts have a fleet's
# worth of history: turns through each day, busiest in working hours, each
# agent at its own pace. Only finished turns, which the conversation does
# not draw; what the agents say begins with today's first message.
rng = random.Random(7)
PACE = {"agcheckout1": 1.0, "agdocs00001": 0.5, "agios000001": 0.7,
        "aginfra0001": 0.8, "agflaky0001": 0.6, "agbilling01": 0.45}
hour = 3600 * 1000
for id, _, _, _, account, _ in AGENTS:
    lines, total, n = [], 0.0, 0
    def line(entry):
        global n
        n += 1
        lines.append(json.dumps(dict(entry, n=n)))
    at = now - 7 * 24 * hour
    line({"k": "note", "e": "started", "i": 0, "account": account, "t": at})
    line({"k": "out", "i": 0, "t": at, "m": {"type": "system", "subtype": "init",
          "session_id": "history-" + id, "model": "opus"}})
    while at < now - 10 * 60 * 1000:
        at += int(rng.uniform(0.3, 1.6) * hour / PACE[id])
        if at >= now - 10 * 60 * 1000:
            break
        local = time.localtime(at / 1000)
        busy = 9 <= local.tm_hour < 19 and local.tm_wday < 5
        if rng.random() > (0.85 if busy else 0.55):
            continue
        usd = round(rng.uniform(0.04, 0.45) * PACE[id] * (1.6 if busy else 0.7), 2)
        total = round(total + usd, 2)
        out = int(usd * 9000)
        line({"k": "out", "i": 0, "t": at, "m": {
            "type": "result", "subtype": "success", "is_error": False, "result": "ok",
            "session_id": "history-" + id, "total_cost_usd": total, "queued_turn_count": 0,
            "usage": {"input_tokens": 12, "output_tokens": out,
                      "cache_read_input_tokens": out * 4, "cache_creation_input_tokens": 0}}})
    line({"k": "note", "e": "exited", "i": 0, "why": "stop", "t": at + 1000})
    open(os.path.join(state, "agents", id, "log.jsonl"), "w").write("\n".join(lines) + "\n")
print("seeded", root)
