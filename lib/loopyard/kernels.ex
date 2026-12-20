defmodule Loopyard.Kernels do
  @moduledoc """
  What each machine's kernel last said (`LoopyardKernel.Contract`), kept in
  memory as the machines' live state is (`Loopyard.Machines`), and said on
  the machines topic as it changes, so their pages follow it live.

  Per machine: whether its kernel is linked now (`connected`) and how
  (`via`), what it is (`about`: its build, OTP, Elixir...), the bundle it
  runs, how it got there (`state`), the last step it said (`step`), and
  when.

  It also keeps the health gate. A bundle on trial is good once the runner
  it runs has reached this server on the machine link and said, among its
  facts, that it runs that bundle (`LoopyardRunner.UnderKernel.facts/0`):
  then its kernel is told `{:good, hash}`. Until then the kernel waits,
  and rolls back by itself if it waits too long.
  """
  use GenServer

  @table __MODULE__
  @topic "machines"

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Every machine's kernel, as a map from machine id."
  def all do
    Map.new(:ets.tab2list(@table))
  rescue
    ArgumentError -> %{}
  end

  @doc "One machine's kernel, or nil."
  def get(id) do
    case :ets.lookup(@table, id) do
      [{^id, kernel}] -> kernel
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc """
  A kernel said hello on connection `pid` (which is watched: when it goes,
  the kernel is away).
  """
  def checked_in(id, pid, via, about, running, state),
    do: GenServer.cast(__MODULE__, {:checked_in, id, pid, via, about, running, state})

  @doc "A kernel said a step (`LoopyardKernel.Contract.event?/1`)."
  def progress(id, event), do: GenServer.cast(__MODULE__, {:progress, id, event})

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
    Loopyard.subscribe(@topic)
    {:ok, %{}}
  end

  @impl true
  def handle_cast({:checked_in, id, pid, via, about, running, state}, monitors) do
    monitors = watch(monitors, id, pid)

    step =
      case state do
        {:rolled_back, from, why} -> {:rolled_back, from, running, why}
        _ -> nil
      end

    put(id, %{
      machine: id,
      connected: true,
      pid: pid,
      via: via,
      about: about,
      running: running,
      state: state,
      step: step,
      at: Loopyard.now()
    })

    {:noreply, monitors}
  end

  def handle_cast({:progress, id, event}, monitors) do
    with %{} = kernel <- get(id) do
      kernel = %{kernel | step: event, at: Loopyard.now()}

      kernel =
        case event do
          {:trial, hash} ->
            %{kernel | running: hash, state: :trial}

          {:good, hash} ->
            %{kernel | running: hash, state: :good}

          {:rolled_back, from, to, why} ->
            %{kernel | running: to, state: {:rolled_back, from, why}}

          _ ->
            kernel
        end

      put(id, kernel)
      gate(kernel)
    end

    {:noreply, monitors}
  end

  @impl true
  def handle_info({:machines, :changed}, monitors) do
    for {_id, kernel} <- :ets.tab2list(@table), do: gate(kernel)
    {:noreply, monitors}
  end

  def handle_info({:DOWN, ref, :process, _pid, _}, monitors) do
    case Map.pop(monitors, ref) do
      {nil, monitors} ->
        {:noreply, monitors}

      {id, monitors} ->
        with %{} = kernel <- get(id),
             do: put(id, %{kernel | connected: false, pid: nil, at: Loopyard.now()})

        {:noreply, monitors}
    end
  end

  def handle_info(_other, monitors), do: {:noreply, monitors}

  # One connection watched per machine: a new one replaces the old.
  defp watch(monitors, id, pid) do
    monitors =
      for {ref, ^id} <- monitors, reduce: monitors do
        acc ->
          Process.demonitor(ref, [:flush])
          Map.delete(acc, ref)
      end

    Map.put(monitors, Process.monitor(pid), id)
  end

  defp gate(%{state: :trial, running: hash, connected: true, pid: pid, machine: id})
       when is_binary(hash) do
    if Loopyard.Machines.attached?(id) and
         match?(%{"kernel" => %{"bundle" => ^hash}}, Loopyard.Machines.facts(id)),
       do: Tether.cast(pid, {:good, hash})
  end

  defp gate(_kernel), do: :ok

  defp put(id, kernel) do
    :ets.insert(@table, {id, kernel})
    Loopyard.broadcast(@topic, {:machines, :kernel})
  end
end
