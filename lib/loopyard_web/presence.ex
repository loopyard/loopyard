defmodule LoopyardWeb.Presence do
  @moduledoc """
  Who has Loopyard open now, and which agent each is looking at. Every page's
  left column (`RailLive`) puts its person here while it is open, by the id
  they were given (`Loopyard.Person`): a name is only a name, and another
  person may take it after a rename.
  """
  use Phoenix.Presence, otp_app: :loopyard, pubsub_server: Loopyard.PubSub

  @topic "people"

  def subscribe, do: Phoenix.PubSub.subscribe(Loopyard.PubSub, @topic)

  @doc "This process stands for the person `id`, looking at `agent` (an id, or nil)."
  def here(id, agent) when is_binary(id), do: track(self(), @topic, id, %{agent: agent})

  @doc """
  `[%{id, name, agents}]`, by name: the name each has now. Someone with two
  pages or two devices open is one person.
  """
  def people do
    for {id, %{metas: metas}} <- list(@topic),
        person = Loopyard.People.get(id) do
      %{
        id: id,
        name: person.name,
        agents: metas |> Enum.map(& &1.agent) |> Enum.reject(&is_nil/1) |> Enum.uniq()
      }
    end
    |> Enum.sort_by(&{&1.name, &1.id})
  end
end
