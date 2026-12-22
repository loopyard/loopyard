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
    # terminal.js is its own file, loaded only by a Terminal page (the
    # `Terminal` hook), so xterm.js never weighs on the app's own JS. Its
    # stylesheet goes in it as text (`--loader:.css=text`).
    args:
      ~w(js/app.js js/terminal.js --bundle --target=es2020 --outdir=../priv/static/assets --loader:.css=text),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ],
  # screen.js is noVNC (assets/vendor/novnc), loaded only by a Screen page
  # (the `Screen` hook) as a module of its own: noVNC awaits at its top
  # level, which only a module can.
  loopyard_screen: [
    args: ~w(js/screen.js --bundle --format=esm --target=es2022 --outdir=../priv/static/assets),
    cd: Path.expand("../assets", __DIR__)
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

# Phoenix and LiveView both log parameters. Claude accepts a token or
# code. The OpenAI form calls its API key "key". Device links carry codes.
config :phoenix, :filter_parameters, ["password", "token", "secret", "code", "key", "ask"]

import_config "#{config_env()}.exs"
