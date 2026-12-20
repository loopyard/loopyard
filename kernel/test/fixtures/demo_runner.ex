# A stand-in runner, compiled by the tests into a bundle (`LoopyardKernel.TestBundles`),
# never by Mix. DEMO_MODE at compile time: "good" starts; "crash" does not.
defmodule DemoRunner.Secret do
  @moduledoc false
  # A struct only the bundle has, as a runner's would be: it must print and
  # encode as it says, which only protocols consolidated with it can do.
  @derive {Inspect, except: [:token]}
  @derive {JSON.Encoder, only: [:name]}
  defstruct [:name, :token]

  defimpl String.Chars do
    def to_string(secret), do: "secret named " <> secret.name
  end
end

defmodule DemoRunner.Application do
  @moduledoc false
  use Application

  @mode System.get_env("DEMO_MODE", "good")

  @impl true
  def start(_type, _args) do
    if @mode == "crash",
      do: {:error, :demo_crash},
      else: Supervisor.start_link([], strategy: :one_for_one, name: DemoRunner.Supervisor)
  end
end

defmodule DemoRunner do
  @moduledoc false
  # The kernel's call into the bundle.
  def enter(context) do
    :persistent_term.put(:demo_runner_entered, Map.drop(context, [:key]))
    :ok
  end

  def secret, do: %DemoRunner.Secret{name: "x", token: "s3cr3t-token"}
end
