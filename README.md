# Loopyard 2

One place to run and talk to several Claude Code agents, on several Claude
accounts, from a phone or a desktop browser. When an account runs low, an agent
is moved to another and carries on in the same conversation.

Everything about it is in [docs/loopyard-v2.md](docs/loopyard-v2.md): what it
is for, how it is built, what has been measured, what is not done, and how to
run it. Read that first.

Install it on an Apple silicon Mac, or upgrade it:

```bash
curl -fsSL https://loopyard.ai/install.sh | sh
```

```bash
loopyard server start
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
