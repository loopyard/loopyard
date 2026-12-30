defmodule LoopyardWeb.ChatWindowTest do
  use ExUnit.Case, async: true

  alias LoopyardWeb.Chat.Window

  defp messages(numbers),
    do: for(n <- numbers, do: %{id: "m#{n}", kind: :user, text: "message #{n}", at: n})

  defp page(items) do
    %Phoenix.LiveView.Socket{
      private: %{live_temp: %{}, lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }
    |> Phoenix.Component.assign(open: false, queued: [])
    |> Phoenix.LiveView.stream_configure(:items, dom_id: &LoopyardWeb.Chat.dom_id/1)
    |> Window.tail(items)
  end

  # Every step asked for before the first message was drawn: the page kept
  # its place in nothing, and said "3 later" over an empty conversation.
  test "a page with nothing on it yet shows what was said when its steps change" do
    socket = page([])
    assert socket.assigns.page == []
    socket = Window.regroup(socket, messages(1..3), true)
    assert socket.assigns.page == ~w(m1 m2 m3)
    assert socket.assigns.later == 0
  end

  # The agent has said more than the page has been sent when its steps
  # change: the page stopped short of that, and drew nothing after it.
  test "a page on the end stays on it when its steps change as something is said" do
    socket = Window.regroup(page(messages(1..2)), messages(1..3), true)
    assert socket.assigns.page == ~w(m1 m2 m3)
    assert socket.assigns.later == 0

    # What was on its way comes, and then what is said next.
    socket = Enum.reduce(messages(3..4), socket, &Window.arrive/2)
    assert socket.assigns.page == ~w(m1 m2 m3 m4)
    assert socket.assigns.later == 0
  end

  test "a page scrolled up from the end keeps its place when its steps change" do
    said = messages(1..200)
    socket = page(said) |> Window.tail(said, 20, 80)
    socket = Window.regroup(socket, said ++ messages(201..202), true)
    assert hd(socket.assigns.page) == "m21"
    assert List.last(socket.assigns.page) == "m80"
    assert socket.assigns.later == 122
  end
end
