#!/bin/sh
# Saves each scene of the running demo (see README.md) as one HTML file:
#   demo/scenes.sh OUT_DIR
# A file is the page as the browser had it, with its stylesheet inside and
# every script gone, so it is a picture that lays itself out again at any
# width and in light or dark: the website shows it in a frame.
set -e
OUT="$1"; BASE="${BASE:-http://localhost:4141}"
AB="agent-browser --session loopyard-shots"
mkdir -p "$OUT"
# Ana is let in by the demo's one-time link (printed at its start, or
# `loopyard server link --home DIR`), given as JOIN; a session already in
# keeps its cookie.
if [ -n "$JOIN" ]; then
  $AB open "$JOIN" >/dev/null && $AB wait 1500 >/dev/null
  $AB fill 'input[name=name]' Ana >/dev/null 2>&1 && $AB press Enter >/dev/null || true
  $AB wait 1000 >/dev/null
fi
$AB set viewport 1280 890 1 >/dev/null
$AB set media light >/dev/null

scene() { # name path
  $AB open "$BASE$2" >/dev/null
  $AB wait 1800 >/dev/null
  $AB eval "(() => { const d = document.documentElement.cloneNode(true); d.querySelectorAll('script, meta[name=csrf-token], input[name=_csrf_token]').forEach(e => e.remove()); d.querySelectorAll('[data-phx-session]').forEach(e => { e.removeAttribute('data-phx-session'); e.removeAttribute('data-phx-static') }); return '<!doctype html>' + d.outerHTML })()" --json > "$OUT/$1.json"
  python3 - "$OUT/$1" "$BASE" <<'PY'
import json, re, sys, urllib.request
path, base = sys.argv[1], sys.argv[2]
d = json.load(open(path + ".json"))
html = d["data"]["result"] if isinstance(d.get("data"), dict) else d["result"]
link = re.search(r'<link[^>]+rel="stylesheet"[^>]*>', html)
href = re.search(r'href="([^"]+)"', link.group(0)).group(1)
css = urllib.request.urlopen(base + href).read().decode()
# A phone-wide frame has an iPhone's safe areas; a conversation starts at
# its newest end, as the live page does with a script; nothing is pressed.
extra = """
@media (max-width: 500px) { :root { --safe-top: 54px; --safe-bottom: 20px; } }
#conversation { display: flex; flex-direction: column-reverse; }
#conversation > * { margin-bottom: auto; width: 100%; }
html { pointer-events: none; }
"""
html = html.replace(link.group(0), "<style>" + css + extra + "</style>")
html = re.sub(r'<title[^>]*>.*?</title>', '<title>Loopyard</title><meta name="robots" content="noindex">', html, flags=re.S)
open(path + ".html", "w").write(html)
print(path.split("/")[-1] + ".html", len(html))
PY
  rm "$OUT/$1.json"
}

if [ -n "$ONLY" ]; then scene $ONLY; exit 0; fi
scene chat /agents/agcheckout1
scene queue /agents/agcheckout1
scene fleet /inference
scene agents /
scene accounts /accounts
scene machines /machines
scene ports /agents/agdocs00001
scene question /agents/agios000001
scene subagent /agents/aginfra0001
scene decision /agents/agbilling01
