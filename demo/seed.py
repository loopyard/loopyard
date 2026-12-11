#!/usr/bin/env python3
"""
Lays out a demo Loopyard: a made-up home folder with projects in it, two
accounts whose tokens are not real, and the agents of demo/scenes.py.
Usage: seed.py DIR   (DIR/home is the made-up home, DIR/state is --home)
"""
import hashlib
import json
import os
import secrets
import sys
import time

root = os.path.abspath(sys.argv[1])
home, state = os.path.join(root, "home"), os.path.join(root, "state")
now = int(time.time() * 1000)

ACCOUNTS = [("acctwork01", "Work", "demo-work"), ("acctpers01", "Personal", "demo-personal")]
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
for id, name, token in ACCOUNTS:
    # Its tokens are not real, so it counts as checked and working, and is not
    # asked again for a long while (a real check would say sign-in refused).
    json.dump({"id": id, "name": name, "created_at": now, "limits": {}, "limits_at": None,
               "login": None, "signed_at": None,
               "check": {"ok": True, "at": now + 10 * 365 * 86400 * 1000}},
              open(os.path.join(state, "accounts", id + ".json"), "w"))
    path = os.path.join(state, "accounts", id + ".token")
    open(path, "w").write(token)
    os.chmod(path, 0o600)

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
print("seeded", root)
