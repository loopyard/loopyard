defmodule Loopyard.Remote.Renewal do
  @moduledoc """
  Hears of a renewal without anyone opening a page. Loopyard Pro belongs to
  this server, so while it uses Loopyard's own relay it asks the shop by
  itself (`Loopyard.Remote.Shop.look/0`, its pin and no receipts): soon
  after starting, twice a day, and when the relay will not have it although
  the place kept here says it runs (a refund, or an answer grown old), at
  most once in ten minutes.

  Not heard, nothing changes: the last answer stands until its own end,
  which has the shop's days of grace in it.
  """
  use GenServer

  alias Loopyard.Remote
  alias Loopyard.Remote.Shop

  @soon :timer.minutes(1)
  @every :timer.hours(12)
  @apart :timer.minutes(10)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])

  @impl true
  def init(opts) do
    Remote.subscribe()
    Process.send_after(self(), :look, opts[:soon] || @soon)
    {:ok, %{looked: nil, every: opts[:every] || @every, apart: opts[:apart] || @apart}}
  end

  @impl true
  def handle_info(:look, state) do
    Process.send_after(self(), :look, state.every)
    {:noreply, look(state)}
  end

  def handle_info(:remote, state) do
    if Shop.runs?() and turned_away?(Remote.status()) and rested?(state),
      do: {:noreply, look(state)},
      else: {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # Away from this process: the shop may take its time.
  defp look(state) do
    if Remote.gateway?(Remote.config()), do: Task.start(&Shop.look/0)
    %{state | looked: now()}
  end

  defp turned_away?(%{up: false, error: error}) when is_binary(error), do: error =~ "not let in"
  defp turned_away?(_status), do: false

  defp rested?(%{looked: nil}), do: true
  defp rested?(state), do: now() - state.looked >= state.apart

  defp now, do: System.monotonic_time(:millisecond)
end
