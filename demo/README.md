# The demo

A Loopyard with made-up work in it, for pictures (the website's screenshots).
Nothing here calls a model: `demo/claude` is a scripted stand-in that plays
`demo/scenes.py`, one turn for each message an agent is sent.

    python3 demo/seed.py ~/loopyard-demo
    HOME=~/loopyard-demo/home PATH="$PWD/demo:$PATH" \
      ~/.local/bin/loopyard server start --home ~/loopyard-demo/state \
      --port 4141 --ports 4200-4219 --path ~/loopyard-demo/home

It prints a one-time link: give it to the scripts as `JOIN=...`. Then send
each agent its first message (the prompts are in the website
repo's notes on screenshots) and take the pictures. Stop it with
`loopyard server stop --agents --home ~/loopyard-demo/state`. The demo home
must be under your real home folder.
