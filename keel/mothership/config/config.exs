import Config

config :logger, level: :warning

# A stack called good is good at once; the tests of the wait set their own.
config :keel, settle_ms: 0
