defmodule LoopyardWeb.Presence do
  @moduledoc """
  Who has Loopyard open now, and which agent each is looking at. Every page's
  left column (`RailLive`) puts its browser's name here while it is open.
  """
  use Phoenix.Presence, otp_app: :loopyard, pubsub_server: Loopyard.PubSub

  @topic "people"

  def subscribe, do: Phoenix.PubSub.subscribe(Loopyard.PubSub, @topic)

  @doc "This process stands for `name`, looking at `agent` (an id, or nil)."
  def here(name, agent), do: track(self(), @topic, key(name), %{name: name, agent: agent})

  @doc """
  What makes two names the same person: the letters, whatever their case and
  spacing. One person on a desk and a phone types "Brad Gessler" and
  "brad gessler " and is still one.
  """
  def key(name), do: name |> String.downcase() |> String.split() |> Enum.join(" ")

  @doc "Whether two names are one person's."
  def same?(a, b) when is_binary(a) and is_binary(b), do: key(a) == key(b)
  def same?(_, _), do: false

  @doc "`[{name, [agent id]}]`, by name. Someone with two pages or two devices open is one person."
  def people do
    @topic
    |> list()
    |> Enum.map(fn {_key, %{metas: metas}} ->
      {hd(metas).name, metas |> Enum.map(& &1.agent) |> Enum.reject(&is_nil/1) |> Enum.uniq()}
    end)
    |> Enum.sort()
  end
end
