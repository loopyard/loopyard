defmodule LoopyardWeb.RailResortTest do
  # Two agents busy at once do not swap places at every step: the list
  # moves at once, then rests a few seconds before it moves again.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  defp busy(at), do: %{phase: :working, waiting: false, online: true, at: at, queued: 0}
  defp ready(at), do: %{phase: :ready, waiting: false, online: true, at: at, queued: 0}

  defp order(view, names) do
    html = render(view)

    names
    |> Enum.map(&{&1, :binary.match(html, &1)})
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  test "moves at once, rests, then takes in what changed meanwhile", ctx do
    a = agent(ctx, %{"name" => "Alder"})
    b = agent(ctx, %{"name" => "Birch"})
    {:ok, view, _} = live_isolated(build_conn(), LoopyardWeb.RailLive, session: %{})

    send(view.pid, {:agent_status, a.id, busy(2_000)})
    send(view.pid, {:agent_status, b.id, busy(1_000)})
    assert order(view, ["Alder", "Birch"]) == ["Alder", "Birch"]

    # A step of Alder's sorts at once, and the list starts to rest.
    send(view.pid, {:agent_status, a.id, busy(2_500)})
    assert order(view, ["Alder", "Birch"]) == ["Alder", "Birch"]

    # Resting: Birch's step does not move it yet.
    send(view.pid, {:agent_status, b.id, busy(3_000)})
    assert order(view, ["Alder", "Birch"]) == ["Alder", "Birch"]

    # The rest is over: it moves.
    send(view.pid, :resort)
    assert order(view, ["Alder", "Birch"]) == ["Birch", "Alder"]

    # A change of state moves a row even while resting: Birch at rest
    # drops below at once.
    send(view.pid, {:agent_status, a.id, busy(4_000)})
    send(view.pid, {:agent_status, b.id, %{ready(3_000) | phase: :idle}})
    assert order(view, ["Alder", "Birch"]) == ["Alder", "Birch"]
  end
end
