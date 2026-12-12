#!/bin/sh
# Takes the website's pictures from the running demo (see README.md):
#   demo/shoot.sh OUT_DIR
# Each scene twice over: desk and phone, light and dark. A desk picture is
# 1280x890 at 2x (the narrowest width that still has the right column); a
# phone picture is 390x844 at 2x with an iPhone's safe areas put in, so the
# site can draw the island over it.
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

shot() { # name path
  for theme in light dark; do
    for size in desktop mobile; do
      suffix=""; [ "$theme" = dark ] && suffix="-dark"
      $AB open "$BASE$2" >/dev/null
      if [ "$size" = desktop ]; then $AB set viewport 1280 890 2 >/dev/null
      else $AB set viewport 390 844 2 >/dev/null; fi
      $AB set media "$theme" >/dev/null
      $AB open "$BASE$2" >/dev/null
      $AB wait 1800 >/dev/null
      [ "$size" = mobile ] && $AB eval "document.documentElement.style.setProperty('--safe-top','54px');document.documentElement.style.setProperty('--safe-bottom','20px');var c=document.getElementById('conversation');if(c){c.scrollTop=c.scrollHeight};1" >/dev/null
      [ -n "$3" ] && $AB eval "$3" >/dev/null && $AB wait 600 >/dev/null
      width=$($AB eval "innerWidth")
      $AB screenshot "$OUT/$1-$size$suffix.png" >/dev/null
      echo "$1-$size$suffix.png  innerWidth=$width"
    done
  done
}

if [ -n "$ONLY" ]; then shot $ONLY; exit 0; fi
shot chat /agents/agcheckout1
shot fleet /inference
shot agents /
shot accounts /accounts
shot machines /machines
shot ports /agents/agdocs00001
shot question /agents/agios000001
shot subagent /agents/aginfra0001
shot decision /agents/agbilling01

# Last, because it leaves two messages waiting on the working agent.
$AB set viewport 1280 890 2 >/dev/null
$AB open "$BASE/agents/agcheckout1" >/dev/null
$AB wait 1500 >/dev/null
for text in "Also add a test for a coupon that takes the cart to exactly \$50." \
            "And check the tax line still rounds the same way."; do
  $AB fill textarea "$text" >/dev/null
  $AB press Enter >/dev/null
  $AB wait 700 >/dev/null
done
shot queue /agents/agcheckout1
