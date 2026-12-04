defmodule LoopyardWeb.MachinesLive do
  @moduledoc "The machines: which have a runner attached, what is on them, what they are running."
  use LoopyardWeb, :live_view

  alias Loopyard.Machines

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Machines.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Machines", error: nil, made: nil, added: 0, address: nil)
     |> load()}
  end

  # The address this page was opened at is the one a runner should dial,
  # unless it is this machine's own name for itself, which no other machine
  # can reach.
  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)

    address =
      if host in ["localhost", "127.0.0.1", "::1"],
        do: nil,
        else: "#{scheme}://#{host}#{if port in [80, 443], do: "", else: ":#{port}"}"

    {:noreply, assign(socket, address: address, id: params["id"])}
  end

  defp load(socket), do: assign(socket, machines: Machines.list(), agents: Loopyard.Agents.list())

  @impl true
  def handle_event("add", %{"name" => name}, socket) do
    case Machines.create(name) do
      {:ok, {machine, token}} ->
        {:noreply,
         socket
         |> assign(made: %{name: machine.name, token: token}, error: nil)
         |> update(:added, &(&1 + 1))
         |> load()}

      {:error, text} ->
        {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    cond do
      Enum.any?(socket.assigns.agents, &(&1.machine_id == id)) ->
        {:noreply, put_flash(socket, :error, "Agents still live on that machine.")}

      match?({:error, _}, Machines.remove(id)) ->
        {:noreply, put_flash(socket, :error, "This machine cannot be removed.")}

      true ->
        {:noreply, socket |> load() |> push_patch(to: ~p"/machines")}
    end
  end

  @impl true
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  defp installed(facts) do
    [{"Claude Code", facts["claude"]}, {"Codex", facts["codex"]}, {"Xcode", facts["xcode"]}]
    |> Enum.filter(fn {_name, version} -> is_binary(version) end)
    |> Enum.map_join(" · ", fn {name, version} ->
      "#{name} #{version |> String.replace(~r/^(Xcode|codex-cli)\s*/i, "") |> String.replace(" (Claude Code)", "")}"
    end)
  end

  # Only said when it is off, and only about what it stops: a picture of the
  # Mac's own screen or of a Mac app's window. A web page in a headless
  # browser and an app in the iOS Simulator are pictured without it.
  defp screen_capture(%{"screen_capture" => false} = facts) do
    app = facts["screen_capture_app"] || "the app Loopyard was started from"

    "Agents here can take pictures of web pages (in a headless browser) and of the iOS " <>
      "Simulator. To let them picture this Mac's own screen and app windows too, allow " <>
      "#{app} under System Settings → Privacy & Security → Screen Recording, " <>
      "then start Loopyard again."
  end

  defp screen_capture(_facts), do: nil

  # What to type on the machine being added. The token is not part of it: a
  # command line shows in the process list and stays in shell history.
  defp join_command(address, name) do
    url = address || "http://ADDRESS:#{Application.get_env(:loopyard, :port, 4040)}"

    name =
      if name =~ ~r/\A[\w.-]+\z/, do: name, else: "'" <> String.replace(name, "'", "'\\''") <> "'"

    "curl -fsSL #{url}/install.sh | sh -s -- #{name}"
  end

  # "macOS · Apple silicon" rather than what the Erlang VM calls them.
  defp system(facts) do
    os =
      case facts["os"] do
        "unix/darwin" -> "macOS"
        "unix/linux" -> "Linux"
        other -> other
      end

    chip =
      case facts["arch"] do
        "aarch64" <> _ when os == "macOS" -> "Apple silicon"
        "aarch64" <> _ -> "ARM"
        "arm" <> _ -> "ARM"
        "x86_64" <> _ -> "Intel"
        other -> other
      end

    [os, chip] |> Enum.filter(& &1) |> Enum.join(" · ")
  end

  defp agents_on(agents, m) do
    case Enum.count(agents, &(&1.machine_id == m.machine.id)) do
      0 -> "No agents"
      1 -> "1 agent"
      n -> "#{n} agents"
    end
  end

  attr :m, :map, required: true

  defp attached(assigns) do
    ~H"""
    <.state
      label={
        cond do
          @m.attached -> "Attached"
          @m.outdated -> "Needs updating"
          true -> "Offline"
        end
      }
      tone={if @m.attached, do: :good, else: :bad}
    />
    """
  end

  @impl true
  def render(%{live_action: :show} = assigns) do
    assigns =
      assign(assigns,
        m: Enum.find(assigns.machines, &(&1.machine.id == assigns.id)),
        here: Enum.filter(assigns.agents, &(&1.machine_id == assigns.id))
      )

    ~H"""
    <.shell
      active={:machines}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title={@m && @m.machine.name}
      hero
      back={~p"/machines"}
      back_label="Machines"
    >
      <:action :if={@m}><.attached m={@m} /></:action>
      <p :if={!@m} class="px-3 text-body">There is no such machine.</p>
      <div :if={@m} class="max-w-2xl space-y-2 px-3">
        <p :if={@m.machine.local} class="text-body">The machine Loopyard itself runs on.</p>
        <p :if={@m.outdated} class="text-body">
          Its runner is from another version of Loopyard and was turned away. Run the install line on that machine again to bring it up to date.
        </p>
        <.note :if={!@m.attached and !@m.outdated}>
          No runner is attached. Agents here wait until one is.
        </.note>
        <.facts
          :if={@m.attached}
          facts={[
            {"System", system(@m.facts)},
            {"Installed", installed(@m.facts)},
            {"Now", @m.vitals && vitals(@m.vitals, @m.facts)}
          ]}
        />
        <.note :if={@m.attached and screen_capture(@m.facts)} small>
          {screen_capture(@m.facts)}
        </.note>
      </div>
      <.section :if={@m} label={"Agents on " <> @m.machine.name}>
        <.note :if={@here == []} quiet class="px-3">None.</.note>
        <.rows :if={@here != []} class="max-w-2xl">
          <.row :for={agent <- @here} navigate={~p"/agents/#{agent.id}"}>
            {agent.name}
            <:trail><.status status={Loopyard.Agents.status(agent)} /></:trail>
          </.row>
        </.rows>
      </.section>
      <:side :if={@m && !@m.machine.local}>
        <.section label="This machine" gutter>
          <.note>To update it or start its runner again, run this there:</.note>
          <.code text={join_command(@address, @m.machine.name)} />
          <.button
            kind={:danger}
            phx-click="remove"
            phx-value-id={@m.machine.id}
            data-confirm={"Remove #{@m.machine.name}?"}
          >
            Remove machine
          </.button>
        </.section>
      </:side>
    </.shell>
    """
  end

  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell
      active={:machines}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      narrow
      title="Add a machine"
      back={~p"/machines"}
      back_label="Machines"
    >
      <div class="px-3">
        <.note class="pb-4">
          A machine is anything a runner runs on: another Mac, a Linux server, a VM. Name it here and
          you get one line to run there, which installs Loopyard and joins it. It needs Claude Code,
          and does not need to be signed in to Claude.
        </.note>
        <form id="add-machine" phx-submit="add" class="space-y-4">
          <.alert :if={@error}>{@error}</.alert>
          <.field label="Name">
            <input
              id={"machine-name-#{@added}"}
              type="text"
              name="name"
              class={input_class()}
              autocomplete="off"
            />
          </.field>
          <.button type="submit" kind={:primary}>Add machine</.button>
        </form>
      </div>
      <.section :if={@made} id="made" label={"Join " <> @made.name} gutter>
        <p class="text-body">
          Run this on that machine. It works out what the machine is, fetches Loopyard from here and starts its runner:
        </p>
        <.code text={join_command(@address, @made.name)} />
        <.note :if={!@address} small>
          You opened this page on this machine itself, at an address no other machine can reach.
          Put the address the other machine would use in place of ADDRESS, and start Loopyard
          with --bind so that it can be reached there.
        </.note>
        <p class="text-body">It asks for this join token, which is shown once:</p>
        <.code id="join-token" text={@made.token} />
      </.section>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:machines} socket={@socket} me={assigns[:me]} flash={@flash} title="Machines">
      <.tiles>
        <.tile
          :for={m <- @machines}
          id={"machine-" <> m.machine.id}
          to={~p"/machines/#{m.machine.id}"}
          title={m.machine.name}
        >
          <:state><.attached m={m} /></:state>
          <:line>
            {[
              m.machine.local && "This machine",
              m.attached && system(m.facts),
              agents_on(@agents, m)
            ]
            |> Enum.filter(& &1)
            |> Enum.join(" · ")}
          </:line>
          <:line :if={m.attached and m.vitals}>{vitals(m.vitals, m.facts)}</:line>
        </.tile>
        <.add_tile to={~p"/machines/new"} label="Add a machine" />
      </.tiles>
    </.shell>
    """
  end
end
