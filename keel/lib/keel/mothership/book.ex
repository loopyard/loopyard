defmodule Keel.Mothership.Book do
  @moduledoc """
  What each kernel last said, kept in memory (ETS, read without asking
  this process), and the health gate.

  Per kernel id: whether it is linked now (`connected`), the `assigns` it
  was let in with, what it is (`about`), the bundle it runs (`running`),
  how it got there (`state`), the last step it said (`step`), and `at`
  (milliseconds since the epoch).

  The gate: a bundle on trial is good when the host's `healthy?.(id,
  hash)` says so. It is asked when the kernel says it is on trial, and
  whenever the host says something changed (`recheck/1`, or any message
  this process gets for which `recheck?:` says yes); then the kernel is
  told `{:good, hash}`. Until then the kernel waits, and rolls back by
  itself if it waits too long.

  Options: `name:` (required, also the table's name), `healthy?:`
  (`fn id, hash -> boolean`, default never), `on_change:` (`fn id, kernel
  -> any`, after every change), `subscribe:` (`fn -> any`, called once at
  start, to subscribe to what the host broadcasts), `recheck?:` (`fn
  message -> boolean`, default yes).
  """
  use GenServer

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))

  def child_spec(opts),
    do: %{id: Keyword.fetch!(opts, :name), start: {__MODULE__, :start_link, [opts]}}

  @doc "Every kernel, as a map from its id."
  def all(book) do
    Map.new(:ets.tab2list(book))
  rescue
    ArgumentError -> %{}
  end

  @doc "One kernel, or nil."
  def get(book, id) do
    case :ets.lookup(book, id) do
      [{^id, kernel}] -> kernel
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc false
  def checked_in(book, id, pid, assigns, about, running, state),
    do:
      GenServer.cast(
        book,
        {:checked_in, id, pid, Map.delete(assigns, :keel), about, running, state}
      )

  @doc false
  def progress(book, id, event), do: GenServer.cast(book, {:progress, id, event})

  @doc "Ask the health rule again for every kernel on trial."
  def recheck(book), do: send(book, :recheck)

  @doc false
  def retry(book, id, hash), do: :ets.insert(retries(book), {id, hash})

  @doc false
  def retried?(book, id, hash) do
    case :ets.take(retries(book), id) do
      [{^id, ^hash}] -> true
      _ -> false
    end
  rescue
    ArgumentError -> false
  end

  defp retries(book), do: :"#{book}.Retries"

  @impl true
  def init(opts) do
    name = Keyword.fetch!(opts, :name)
    :ets.new(name, [:named_table, :set, :protected, read_concurrency: true])
    :ets.new(retries(name), [:named_table, :set, :public])
    if subscribe = opts[:subscribe], do: subscribe.()

    {:ok,
     %{
       name: name,
       monitors: %{},
       healthy: Keyword.get(opts, :healthy?, fn _, _ -> false end),
       on_change: Keyword.get(opts, :on_change, fn _, _ -> :ok end),
       recheck: Keyword.get(opts, :recheck?, fn _ -> true end)
     }}
  end

  @impl true
  def handle_cast({:checked_in, id, pid, assigns, about, running, state}, s) do
    s = watch(s, id, pid)

    step =
      case state do
        {:rolled_back, from, why} -> {:rolled_back, from, running, why}
        _ -> nil
      end

    put(s, id, %{
      id: id,
      connected: true,
      pid: pid,
      assigns: assigns,
      about: about,
      running: running,
      state: state,
      step: step,
      at: System.os_time(:millisecond)
    })

    {:noreply, s}
  end

  # A step that changes nothing but a count (fetching, n of m) is taken at
  # most every 200 ms: a kernel that says it faster is not heard faster,
  # and the host's pages are not redrawn for each.
  def handle_cast({:progress, id, event}, s) do
    now = System.os_time(:millisecond)

    with %{} = kernel <- get(s.name, id),
         false <- counting?(event) and counting?(kernel.step) and now - kernel.at < 200 do
      kernel = %{kernel | step: event, at: now}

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

      put(s, id, kernel)
      gate(s, kernel)
    end

    {:noreply, s}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _}, s) do
    case Map.pop(s.monitors, ref) do
      {nil, _} ->
        {:noreply, s}

      {id, monitors} ->
        s = %{s | monitors: monitors}

        with %{} = kernel <- get(s.name, id),
             do:
               put(s, id, %{kernel | connected: false, pid: nil, at: System.os_time(:millisecond)})

        {:noreply, s}
    end
  end

  def handle_info(message, s) do
    if message == :recheck or safely(fn -> s.recheck.(message) end),
      do: for({_id, kernel} <- :ets.tab2list(s.name), do: gate(s, kernel))

    {:noreply, s}
  end

  defp counting?(step), do: is_tuple(step) and elem(step, 0) == :fetching

  # One connection watched per kernel: a new one replaces the old.
  defp watch(s, id, pid) do
    monitors =
      for {ref, ^id} <- s.monitors, reduce: s.monitors do
        acc ->
          Process.demonitor(ref, [:flush])
          Map.delete(acc, ref)
      end

    %{s | monitors: Map.put(monitors, Process.monitor(pid), id)}
  end

  defp gate(s, %{state: :trial, running: hash, connected: true, pid: pid, id: id})
       when is_binary(hash) do
    if safely(fn -> s.healthy.(id, hash) end), do: Tether.cast(pid, {:good, hash})
  end

  defp gate(_s, _kernel), do: :ok

  defp safely(fun) do
    fun.() == true
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp put(s, id, kernel) do
    :ets.insert(s.name, {id, kernel})
    safely(fn -> s.on_change.(id, kernel) end)
  end
end
