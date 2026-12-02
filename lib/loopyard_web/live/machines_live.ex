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
  def handle_params(_params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)

    address =
      if host in ["localhost", "127.0.0.1", "::1"],
        do: nil,
        else: "#{scheme}://#{host}#{if port in [80, 443], do: "", else: ":#{port}"}"

    {:noreply, assign(socket, address: address)}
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
        {:noreply, load(socket)}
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

  # Only said when it is off: then nothing Claude runs there can take a picture
  # of the screen or of an app's window, and one switch in System Settings is
  # what changes it.
  defp screen_capture(%{"screen_capture" => false} = facts) do
    app = facts["screen_capture_app"] || "the app Loopyard was started from"

    "Cannot take pictures of the screen. To let agents here do that, allow " <>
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

    "loopyard runner start --url #{url} --name #{name}"
  end

  defp running(%{"procs" => procs}), do: Enum.count(procs, &(&1["exited"] == false))
  defp running(_), do: 0

  defp memory(%{"procs" => procs}) do
    case Enum.sum(for %{"rss_kb" => kb} <- procs, is_integer(kb), do: kb) do
      0 -> nil
      kb -> "#{div(kb, 1024)} MB"
    end
  end

  defp memory(_), do: nil

  # A load figure means nothing without the number of cores it is spread over.
  defp load_avg(%{"load" => [one | _]}, facts) when is_number(one) do
    case facts["cores"] do
      cores when is_integer(cores) -> "load #{round(one)} on #{cores} cores"
      _ -> "load #{round(one)}"
    end
  end

  defp load_avg(_vitals, _facts), do: nil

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

  @impl true
  def render(assigns) do
    ~H"""
    <.shell active={:machines} flash={@flash}>
      <.page_title title="Machines" />
      <ul class="space-y-px">
        <li
          :for={m <- @machines}
          class="flex min-h-row items-start gap-3 rounded-lg px-3 py-2"
          id={"machine-" <> m.machine.id}
        >
          <div class="min-w-0 flex-1">
            <p class="flex items-baseline gap-3 text-body font-medium">
              <span class="min-w-0 truncate">
                {m.machine.name}<span
                  :if={m.machine.local}
                  class="font-normal text-neutral-500 dark:text-neutral-400"
                > · this machine</span>
              </span>
              <span class={[
                "ml-auto whitespace-nowrap text-meta",
                if(m.attached,
                  do: "text-brand-moss dark:text-brand-moss-bright",
                  else: "text-brand-rose dark:text-brand-rose-bright"
                )
              ]}>
                {if m.attached, do: "Attached", else: "Offline"}
              </span>
            </p>
            <p :if={m.attached} class="text-meta text-neutral-500 dark:text-neutral-400">
              {system(m.facts)}
            </p>
            <p
              :if={m.attached and installed(m.facts) != ""}
              class="text-meta text-neutral-500 dark:text-neutral-400"
            >
              {installed(m.facts)}
            </p>
            <p
              :if={m.attached and screen_capture(m.facts)}
              class="pt-1 text-meta text-neutral-700 dark:text-neutral-200"
            >
              {screen_capture(m.facts)}
            </p>
            <p :if={m.attached and m.vitals} class="text-meta text-neutral-500 dark:text-neutral-400">
              {[
                "#{running(m.vitals)} running",
                memory(m.vitals),
                load_avg(m.vitals, m.facts)
              ]
              |> Enum.filter(& &1)
              |> Enum.join(" · ")}
            </p>
          </div>
          <.button
            :if={!m.machine.local}
            kind={:danger}
            phx-click="remove"
            phx-value-id={m.machine.id}
            data-confirm={"Remove #{m.machine.name}?"}
          >
            Remove
          </.button>
        </li>
      </ul>

      <section :if={@made} class="pt-10" id="made">
        <.group_label label={"Join " <> @made.name} />
        <div class="space-y-3 px-3">
          <p class="text-body">Start a runner on that machine:</p>
          <pre class="whitespace-pre-wrap break-words rounded-lg bg-black/5 p-3 font-mono text-meta dark:bg-white/10">{join_command(@address, @made.name)}</pre>
          <p :if={!@address} class="text-meta text-neutral-600 dark:text-neutral-300">
            You opened this page on this machine itself, at an address no other machine can reach.
            Put the address the other machine would use in place of ADDRESS, and start Loopyard
            with --bind so that it can be reached there.
          </p>
          <p class="text-body">It asks for the join token. This is shown once:</p>
          <pre
            id="join-token"
            class="whitespace-pre-wrap break-words rounded-lg bg-black/5 p-3 font-mono text-meta dark:bg-white/10"
          >{@made.token}</pre>
        </div>
      </section>

      <section class="pt-10">
        <.group_label label="Add a machine" />
        <div class="px-3">
          <p class="pb-4 text-body text-neutral-600 dark:text-neutral-300">
            A machine is anything a runner runs on: another Mac, a Linux server, a VM. It needs Loopyard and
            Claude Code installed. It does not need to be signed in to Claude.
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
      </section>
    </.shell>
    """
  end
end
