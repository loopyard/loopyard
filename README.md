# Loopyard 2

Loopyard turns the computers you have into one machine for coding agents. Its
nodes pool their CPU and memory, and any of them can sleep, drop off or never
come back: that is expected, and the rest carry on. (The exception, for now, is
the one running the server.) Sign in to Claude and Codex once, for all of them,
and talk to your agents from a phone or a browser. When an account runs low, an
agent moves to another and carries on in the same conversation.

The nodes talk over [Tether](https://github.com/loopyard/tether), which is built
for links that fail: what was asked of a node was answered, was never sent, or
is unknown, and Loopyard is written for all three.

Everything about it is in [docs/loopyard-v2.md](docs/loopyard-v2.md): what it
is for, how it is built, what has been measured, what is not done, and how to
run it. Read that first.

Install it on an Apple silicon Mac, or upgrade it:

```bash
curl -fsSL https://loopyard.ai/install.sh | sh
```

```bash
loopyard
```

Then open http://localhost:4040.

To work on it from a checkout:

```bash
mix setup
```

```bash
mix phx.server
```

Loopyard 1 is at the `loopyard-1` tag and in this repository's history.
