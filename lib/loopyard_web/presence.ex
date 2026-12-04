defmodule LoopyardWeb.Presence do
  @moduledoc """
  Who has Loopyard open now, and which agent each is looking at. Every page's
  left column (`RailLive`) puts its browser's name here while it is open.
  """
  use Phoenix.Presence, otp_app: :loopyard, pubsub_server: Loopyard.PubSub

  @topic "people"

  def subscribe, do: Phoenix.PubSub.subscribe(Loopyard.PubSub, @topic)

  @doc "This process stands for `name`, looking at `agent` (an id, or nil)."
  def here(name, agent), do: track(self(), @topic, name, %{agent: agent})

  @doc "`[{name, [agent id]}]`, by name. Someone with two pages open is one person."
  def people do
    @topic
    |> list()
    |> Enum.map(fn {name, %{metas: metas}} ->
      {name, metas |> Enum.map(& &1.agent) |> Enum.reject(&is_nil/1) |> Enum.uniq()}
    end)
    |> Enum.sort()
  end
end
