defmodule LoopyardRunner.TreeWatch do
  @moduledoc """
  Batch periodic process-tree checks. Even a very slow system process
  listing must leave the process mailbox free for approvals, tool ownership,
  input and Stop. Never use a previous sample to authenticate a tool.
  """
  use GenServer

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: opts[:name] || __MODULE__)

  def check(server, root, known, ref),
    do: GenServer.cast(server, {self(), root, known, ref})

  @doc false
  # Its state's shape, for new code taken by a server as it runs
  # (`Loopyard.StateVersion`): raised when it changes.
  def __state_version__, do: %{version: 1, keys: :any}

  @impl true
  def init(opts), do: {:ok, {opts[:sample] || (&LoopyardRunner.OS.tree_snapshot/0), %{}}}

  @impl true
  def handle_cast({pid, root, known, ref}, {sample, pending}) do
    if map_size(pending) == 0, do: Process.send_after(self(), :sample, 20)
    {:noreply, {sample, Map.put(pending, pid, {root, known, ref})}}
  end

  @impl true
  def handle_info(:sample, {sample, pending}) do
    snapshot = sample.()

    for {pid, {root, known, ref}} <- pending do
      send(pid, {:tree, ref, LoopyardRunner.OS.branch(snapshot, root, known)})
    end

    {:noreply, {sample, %{}}}
  end
end
