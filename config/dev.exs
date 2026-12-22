import Config

config :loopyard, LoopyardWeb.Endpoint,
  code_reloader: true,
  debug_errors: true,
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:loopyard, ~w(--sourcemap=inline --watch)]},
    esbuild_screen:
      {Esbuild, :install_and_run, [:loopyard_screen, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:loopyard, ~w(--watch)]}
  ],
  live_reload: [
    patterns: [
      ~r"priv/static/(?!uploads/).*(js|css|png|jpeg|jpg|gif|svg)$",
      ~r"lib/loopyard_web/.*(ex|heex)$"
    ]
  ]

# Conversations pass through here; at :debug every event is logged with what
# was typed.
config :logger, level: :info

config :phoenix, :plug_init_mode, :runtime
config :phoenix_live_view, debug_heex_annotations: false

# The native app's performance probe (Hyperkit): on while developing, off in
# a packaged server unless settings.json says "probe": true.
config :loopyard, probe: true
