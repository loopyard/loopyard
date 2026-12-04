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
    <span class={[
      "flex-none whitespace-nowrap text-meta font-medium",
      if(@m.attached,
        do: "text-brand-moss dark:text-brand-moss-bright",
        else: "text-brand-rose dark:text-brand-rose-bright"
      )
    ]}>
      {cond do
        @m.attached -> "Attached"
        @m.outdated -> "Needs updating"
        true -> "Offline"
      end}
    </span>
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
    <.shell active={:machines} socket={@socket} me={assigns[:me]} flash={@flash}>
      <p class="px-3 pb-2 text-meta">
        <.link navigate={~p"/machines"} class="text-neutral-500 hover:underline dark:text-neutral-400">
          ‹ Machines
        </.link>
      </p>
      <p :if={!@m} class="px-3 text-body">There is no such machine.</p>
      <div :if={@m}>
        <.page_title title={@m.machine.name}>
          <:action><.attached m={@m} /></:action>
        </.page_title>
        <section class="max-w-2xl space-y-2 px-3">
          <p :if={@m.machine.local} class="text-body">The machine Loopyard itself runs on.</p>
          <p :if={@m.outdated} class="text-body">
            Its runner is from another version of Loopyard and was turned away. Run the install line on that machine again to bring it up to date.
          </p>
          <p
            :if={!@m.attached and !@m.outdated}
            class="text-body text-neutral-600 dark:text-neutral-300"
          >
            No runner is attached. Agents here wait until one is.
          </p>
          <dl :if={@m.attached} class={box_class()}>
            <div
              :for={
                {label, value} <- [
                  {"System", system(@m.facts)},
                  {"Installed", installed(@m.facts)},
                  {"Now", @m.vitals && vitals(@m.vitals, @m.facts)}
                ]
              }
              :if={value not in [nil, ""]}
              class="flex gap-3 px-3 py-2 text-body"
            >
              <dt class="w-24 flex-none text-neutral-500 dark:text-neutral-400">{label}</dt>
              <dd class="min-w-0 flex-1">{value}</dd>
            </div>
          </dl>
          <p
            :if={@m.attached and screen_capture(@m.facts)}
            class="text-meta text-neutral-600 dark:text-neutral-300"
          >
            {screen_capture(@m.facts)}
          </p>
        </section>
        <section class="pt-8">
          <.group_label label={"Agents on " <> @m.machine.name} />
          <p :if={@here == []} class="px-3 text-body text-neutral-500 dark:text-neutral-400">None.</p>
          <ul :if={@here != []} class={[box_class(), "max-w-2xl"]}>
            <li :for={agent <- @here}>
              <.link
                navigate={~p"/agents/#{agent.id}"}
                class="focus-ring flex min-h-11 items-center gap-3 px-3 py-1 text-body hover:bg-black/5 dark:hover:bg-white/10"
              >
                <span class="min-w-0 flex-1 truncate">{agent.name}</span>
                <.status status={Loopyard.Agents.status(agent)} />
              </.link>
            </li>
          </ul>
        </section>
      </div>
      <:side :if={@m && !@m.machine.local}>
        <.group_label label="This machine" />
        <div class="space-y-4 px-3">
          <p class="text-body text-neutral-600 dark:text-neutral-300">
            To update it or start its runner again, run this there:
          </p>
          <pre class="whitespace-pre-wrap break-all rounded-lg bg-black/5 p-3 font-mono text-meta dark:bg-white/10">{join_command(@address, @m.machine.name)}</pre>
          <.button
            kind={:danger}
            phx-click="remove"
            phx-value-id={@m.machine.id}
            data-confirm={"Remove #{@m.machine.name}?"}
          >
            Remove machine
          </.button>
        </div>
      </:side>
    </.shell>
    """
  end

  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell active={:machines} socket={@socket} me={assigns[:me]} flash={@flash} narrow>
      <p class="px-3 pb-2 text-meta">
        <.link navigate={~p"/machines"} class="text-neutral-500 hover:underline dark:text-neutral-400">
          ‹ Machines
        </.link>
      </p>
      <.page_title title="Add a machine" />
      <div class="px-3">
        <p class="pb-4 text-body text-neutral-600 dark:text-neutral-300">
          A machine is anything a runner runs on: another Mac, a Linux server, a VM. Name it here and
          you get one line to run there, which installs Loopyard and joins it. It needs Claude Code,
          and does not need to be signed in to Claude.
        </p>
        <form id="add-machine" phx-submit="add" class="space-y-4">
          <p :if={@error} role="alert" class="text-body text-brand-rose dark:text-brand-rose-bright">
            {@error}
          </p>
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
      <section :if={@made} class="pt-10" id="made">
        <.group_label label={"Join " <> @made.name} />
        <div class="space-y-3 px-3">
          <p class="text-body">
            Run this on that machine. It works out what the machine is, fetches Loopyard from here and starts its runner:
          </p>
          <pre class="whitespace-pre-wrap break-words rounded-lg bg-black/5 p-3 font-mono text-meta dark:bg-white/10">{join_command(@address, @made.name)}</pre>
          <p :if={!@address} class="text-meta text-neutral-600 dark:text-neutral-300">
            You opened this page on this machine itself, at an address no other machine can reach.
            Put the address the other machine would use in place of ADDRESS, and start Loopyard
            with --bind so that it can be reached there.
          </p>
          <p class="text-body">It asks for this join token, which is shown once:</p>
          <pre
            id="join-token"
            class="whitespace-pre-wrap break-words rounded-lg bg-black/5 p-3 font-mono text-meta dark:bg-white/10"
          >{@made.token}</pre>
        </div>
      </section>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:machines} socket={@socket} me={assigns[:me]} flash={@flash}>
      <.page_title title="Machines" />
      <ul class={tiles_class()}>
        <li :for={m <- @machines} class="min-w-0" id={"machine-" <> m.machine.id}>
          <.link
            navigate={~p"/machines/#{m.machine.id}"}
            class={[tile_class(), "focus-ring h-full hover:bg-black/5 dark:hover:bg-white/10"]}
          >
            <span class="flex items-center gap-3">
              <span class="min-w-0 flex-1 truncate text-lead font-semibold">{m.machine.name}</span>
              <.attached m={m} />
            </span>
            <span class="pt-1 text-meta text-neutral-500 dark:text-neutral-400">
              {[
                m.machine.local && "This machine",
                m.attached && system(m.facts),
                agents_on(@agents, m)
              ]
              |> Enum.filter(& &1)
              |> Enum.join(" · ")}
            </span>
            <span
              :if={m.attached and m.vitals}
              class="pt-2 text-meta text-neutral-500 dark:text-neutral-400"
            >
              {vitals(m.vitals, m.facts)}
            </span>
          </.link>
        </li>
        <.add_tile to={~p"/machines/new"} label="Add a machine" />
      </ul>
    </.shell>
    """
  end
end
