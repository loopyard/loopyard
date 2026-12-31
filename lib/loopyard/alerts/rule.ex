defmodule Loopyard.Alerts.Rule do
  @moduledoc """
  A kind of alert. A rule says only what is so: given how everything
  stands (`Loopyard.Alerts.World`), the problems of its kind there are now.
  It keeps nothing, sends nothing, and knows nothing of who is told:
  `Loopyard.Alerts.Policy` decides that, and `Loopyard.Alerts.Ledger`
  remembers what was told. So a rule is tested with a map, and a switch is
  added without touching one.

  What earns one: an agent has stopped, and a person can get it going
  again. What puts itself right (a limit with nowhere to go, a short
  disconnection, an update) is not one.
  """
  alias Loopyard.Alerts.{Alert, World}

  @doc "Its name in a person's choices and in what is sent: \"needs_answer\"."
  @callback kind() :: String.t()

  @doc "What a person choosing sees: a few words."
  @callback label() :: String.t()

  @doc "And one sentence more."
  @callback about() :: String.t()

  @doc "Whether it is on for someone who never chose."
  @callback on?() :: boolean

  @doc "How long the problem must have stood before anyone is told."
  @callback wait_ms() :: non_neg_integer

  @doc "How long the same cause, over and back again, is not told again."
  @callback rest_ms() :: non_neg_integer

  @doc "The problems of this kind there are now."
  @callback open(World.t()) :: [Alert.t()]

  defmacro __using__(_opts) do
    quote do
      @behaviour Loopyard.Alerts.Rule
      alias Loopyard.Alerts.{Alert, World}

      @impl true
      def on?, do: true
      @impl true
      def wait_ms, do: 30_000
      @impl true
      def rest_ms, do: 0

      defoverridable on?: 0, wait_ms: 0, rest_ms: 0
    end
  end
end
