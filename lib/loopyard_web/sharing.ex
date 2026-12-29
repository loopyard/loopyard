defmodule LoopyardWeb.Sharing do
  @moduledoc """
  A machine's screen opened in Screen Sharing from a page: where it opens
  for whoever is looking, starting it, and saying how it goes. The
  machine's page (`LoopyardWeb.MachinesLive`) and the Screen page
  (`LoopyardWeb.ScreenLive`) share it. The carrying is
  `Loopyard.Screens.Forward`'s, over the machines' own links.
  """
  alias Loopyard.{People, Screens}

  @doc """
  What this page's request says of where the person is
  (`Loopyard.Screens.at/2`): read at mount, the only time a live page
  can. A first, static render has none.
  """
  def seen(socket) do
    if Phoenix.LiveView.connected?(socket) do
      peer =
        case Phoenix.LiveView.get_connect_info(socket, :peer_data) do
          %{address: address} -> address
          _ -> nil
        end

      {_what, kind} = People.describe(Hyperkit.Shell.user_agent(socket))

      %{
        here: LoopyardWeb.Remote.here?(socket),
        relayed: LoopyardWeb.Remote.relayed?(socket),
        peer: peer,
        kind: kind
      }
    end
  end

  @doc """
  Where Screen opens, told from where this page's request came:
  `{:at, id, name}`, the machine the person is at, in its own viewer
  (Screen Sharing on a Mac); `{:choose, [{id, name}]}`, Open on, when that
  cannot be told; or `:page`, the in-page viewer, for a phone, a tablet or
  a computer that is no machine here.
  """
  def opens(nil, _machines), do: :page

  def opens(seen, machines) do
    names = Map.new(machines, &{&1.machine.id, &1.machine.name})

    case Screens.at(seen, machines) do
      {:at, id} -> {:at, id, here_words(Enum.find(machines, &(&1.machine.id == id)))}
      {:choose, ids} -> {:choose, Enum.map(ids, &{&1, names[&1]})}
      :none -> :page
    end
  end

  # The machine the person is at, as they would say it.
  defp here_words(%{facts: %{"os" => "unix/darwin"}}), do: "this Mac"
  defp here_words(_m), do: "this computer"

  @doc """
  Open `machine`'s screen on machine `at`, only where the page offered it
  (`offer`, from `opens/2`): what is going on, for `words/3`, or `:no`.
  What happens next comes to the caller as `{:screen_forward, id, said}`.
  """
  def start(machine, offer, at, person, device) do
    named =
      case offer do
        {:at, ^at, here} -> {:ok, here}
        {:choose, list} -> if List.keymember?(list, at, 0), do: {:ok, nil}, else: :no
        _ -> :no
      end

    with {:ok, named} <- named do
      going = %{id: nil, machine: machine, at: at, named: named, said: :waiting}

      case Screens.Forward.start(machine, {:person, person.id, device.id}, at) do
        {:ok, id} -> %{going | id: id}
        {:error, why} -> %{going | said: {:refused, why}}
      end
    end
  end

  @doc """
  What Screen opened in Screen Sharing is doing now, for the machine
  `machine` whose page this is; nil when nothing was opened here.
  """
  def words(%{machine: id, at: at, said: said} = sharing, %{id: id} = machine, machines) do
    there = Enum.find(machines, &(&1.machine.id == at))

    at_name =
      cond do
        sharing[:named] -> sharing.named
        there -> there.machine.name
        true -> "that machine"
      end

    text =
      case said do
        :waiting ->
          "Opening Screen Sharing on #{at_name}."

        :open ->
          "Screen Sharing is open on #{at_name}. It asks for #{machine.name}'s own login."

        {_, reason} ->
          if Screens.viewer_reason?(reason),
            do: Screens.words(reason, at_name),
            else: Screens.words(reason, machine.name)
      end

    upcase_first(text)
  end

  def words(_sharing, _machine, _machines), do: nil

  defp upcase_first(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
end
