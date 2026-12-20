import Config

config :logger, :default_formatter, format: "$time [$level] $message\n"

# Only a program started as a kernel (`-loopyard_kernel boot true`, which
# the launcher gives `runner start`, `runner acp` and the like, or the
# kernel's own release) is a kernel; as a dependency, or in its tests, it
# is a library (`LoopyardKernel.Application`).
if config_env() == :prod, do: config(:loopyard_kernel, boot: true)

# What a person reads in the kernel's terminal or log: its own lines and
# warnings, not Tether's every reconnection.
config :logger, level: :info
