# A stand-in for what a host boots on its kernels, compiled by the tests
# into a bundle (`Keel.TestBundles`), never by Mix. DEMO_MODE at compile
# time: "good" starts; "crash" does not; "hang" never returns from
# starting; "dies" starts and stops a second later.
defmodule DemoApp.Secret do
  @moduledoc false
  # A struct only the bundle has: it must print and encode as it says,
  # which only protocols consolidated with it can do.
  @derive {Inspect, except: [:token]}
  @derive {JSON.Encoder, only: [:name]}
  defstruct [:name, :token]

  defimpl String.Chars do
    def to_string(secret), do: "secret named " <> secret.name
  end
end

defmodule DemoApp.Application do
  @moduledoc false
  use Application

  @mode System.get_env("DEMO_MODE", "good")

  @impl true
  def start(_type, _args) do
    if @mode == "hang", do: Process.sleep(:infinity)

    if @mode == "crash" do
      {:error, :demo_crash}
    else
      {:ok, pid} = Supervisor.start_link([], strategy: :one_for_one, name: DemoApp.Supervisor)
      if @mode == "dies", do: spawn(fn -> Process.sleep(1_000) && Process.exit(pid, :kill) end)
      {:ok, pid}
    end
  end
end

defmodule DemoApp do
  @moduledoc false
  # The kernel's calls into the bundle.
  def enter(context) do
    :persistent_term.put(:demo_app_entered, Map.drop(context, [:key]))
    :ok
  end

  def run(args) do
    :persistent_term.put(:demo_app_ran, args)
    length(args)
  end

  def waits, do: :persistent_term.get(:demo_app_waits, nil)

  def secret, do: %DemoApp.Secret{name: "x", token: "s3cr3t-token"}
end

defmodule DemoApp.State do
  @moduledoc false
  # Its state, format 2: `ledger.json` a list, where format 1 had lines in
  # `ledger.txt`. `:demo_migrates` says how it goes.
  @behaviour Keel.State

  @impl true
  def touches(1, _context), do: ["ledger.txt", "ledger.json", "queue"]

  @impl true
  def migrate(1, %{state_dir: dir}) do
    lines = dir |> Path.join("ledger.txt") |> File.read!() |> String.split("\n", trim: true)
    File.rm!(Path.join(dir, "ledger.txt"))
    File.rm_rf!(Path.join(dir, "queue"))

    case :persistent_term.get(:demo_migrates, :well) do
      :well -> File.write!(Path.join(dir, "ledger.json"), JSON.encode!(lines))
      :badly -> {:error, "no room"}
      :raises -> raise "secret in here"
      :halts -> Process.sleep(:infinity)
    end
  end
end
