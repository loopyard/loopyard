import Config

config :loopyard, LoopyardWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [html: LoopyardWeb.ErrorHTML], layout: false],
  pubsub_server: Loopyard.PubSub,
  live_view: [signing_salt: "loopyard2-lv"]

# The program an agent runs. Tests point this at a stand-in.
config :loopyard, claude_cmd: "claude", local_runner: true

# The native app names itself `LoopyardShell/<build>` in the user agent.
config :hyperkit, product: "LoopyardShell"

config :esbuild,
  version: "0.17.11",
  loopyard: [
    args: ~w(js/app.js --bundle --target=es2020 --outdir=../priv/static/assets),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

config :tailwind,
  version: "3.4.3",
  loopyard: [
    args:
      ~w(--config=tailwind.config.js --input=css/app.css --output=../priv/static/assets/app.css),
    cd: Path.expand("../assets", __DIR__)
  ]

# How busy things are, for the sound Aural makes (packages/aural).
config :aural, level: {Loopyard.Agents, :busy, []}

config :logger, :default_formatter, format: "$time [$level] $message\n"
config :phoenix, :json_library, Jason

# What is never written to a log, whatever the level: an account's token is
# pasted into a form field named `token`.
# A link's code (`/join/<code>`) lets someone in, and `ask` and `to` carry one.
config :phoenix, :filter_parameters, ["password", "token", "secret", "code", "ask"]

import_config "#{config_env()}.exs"
