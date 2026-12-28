defmodule LoopyardWeb.ChatWindowTest do
  use ExUnit.Case, async: true

  alias LoopyardWeb.Chat.Window

  # Every step asked for before the first message was drawn: the page kept
  # its place in nothing, and said "3 later" over an empty conversation.
  test "a page with nothing on it yet shows what was said when its steps change" do
    items = for n <- 1..3, do: %{id: "m#{n}", kind: :user, text: "message #{n}", at: n}

    socket =
      %Phoenix.LiveView.Socket{
        private: %{live_temp: %{}, lifecycle: %Phoenix.LiveView.Lifecycle{}}
      }
      |> Phoenix.Component.assign(open: false, queued: [])
      |> Phoenix.LiveView.stream_configure(:items, dom_id: &LoopyardWeb.Chat.dom_id/1)
      |> Window.tail([])

    assert socket.assigns.page == []
    socket = Window.regroup(socket, items, true)
    assert socket.assigns.page == ~w(m1 m2 m3)
    assert socket.assigns.later == 0
  end
end
