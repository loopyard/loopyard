defmodule LoopyardWeb.MovesLive do
  @moduledoc """
  Several agents moved from one machine to another
  (`Loopyard.Moves.Queue`): for emptying a machine that has too much on it.

  Choose the agents (those not working are ticked) and where they go,
  then read one summary: each agent's folder from and to, its size, and
  whether it can go; the total against the room there. Agents that share
  a folder go together, the folder once. Move begins them one after
  another; the page then lists how each ended, and each agent's own page
  shows its steps as they happen. One that fails does not stop the rest.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, Moves}
  alias Loopyard.Moves.{Queue, Sources}
  import LoopyardWeb.MoveParts, only: [how_far: 1, source: 1]

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket) do
      Queue.subscribe()
      Sources.subscribe()
      Sources.look_again()
      Machines.subscribe()
    end

    socket =
      socket
      |> assign(page_title: "Move agents", from: nil, to: nil, picked: nil, under: "")
      |> assign(plan: nil, working: false, error: nil)
      |> load()

    {:ok, from(socket, params["from"])}
  end

  defp load(socket) do
    machines = for %{machine: machine} <- Machines.list(), do: machine
    # Archived agents too: a pile of projects at rest is what moves first.
    agents = Agents.list() ++ Agents.archived()
    queue = Queue.get()

    # How far the one under way is comes from its own server.
    running? = queue != nil and queue["running"] == true

    if connected?(socket) and running? and not (socket.assigns[:looking] == true),
      do: Process.send_after(self(), :look, 1_000)

    assign(socket,
      machines: machines,
      agents: agents,
      queue: queue,
      sources: Sources.list(),
      looking: running?,
      progress: queue && progress(queue)
    )
  end

  # `%{line:, all:, rate:, left_ms:}` of the agent being moved, or nil.
  defp progress(queue) do
    with %{} = item <- Enum.find(queue["items"], &(&1["state"] == "moving")) do
      case {item["archived"], item["progress"]} do
        {true, %{} = p} ->
          rate = if p["paused"], do: 0, else: p["rate"] || 0
          %{line: waits(p), all: p["all"], rate: rate, left_ms: p["left_ms"]}

        {true, _} ->
          nil

        _ ->
          move = Agents.view(item["agent"])[:move]
          if match?(%{outcome: :going}, move), do: move
      end
    end
  catch
    # Busy: said the next time.
    :exit, _ -> nil
  end

  defp waits(%{"paused" => [_ | _] = names, "until" => until}),
    do:
      "Waiting for #{Enum.join(names, " and ")}, #{until |> div(1000) |> LoopyardWeb.UI.Words.until()} at most."

  defp waits(%{"turn" => true}), do: "Other moves of these machines go first."
  defp waits(_progress), do: nil

  # The machine to move from, and its agents: those at rest are chosen.
  defp from(socket, id) do
    case Enum.find(socket.assigns.machines, &(&1.id == id)) do
      nil ->
        socket

      machine ->
        rows = rows(socket.assigns.agents, machine.id)
        picked = for row <- rows, not row.working and not row.archived, do: row.id
        assign(socket, from: machine, picked: picked, to: nil, plan: nil)
    end
  end

  defp rows(agents, machine) do
    for agent <- agents, agent.machine_id == machine do
      status = Agents.status(agent)

      %{
        id: agent.id,
        name: agent.name,
        folder: agent.folder,
        archived: agent.archived,
        working: status.phase == :working,
        moving: status[:moving_machine] != nil
      }
    end
    |> Enum.sort_by(&{&1.archived, String.downcase(&1.name)})
  end

  defp targets(assigns) do
    for machine <- assigns.machines, assigns.from, machine.id != assigns.from.id do
      %{id: machine.id, name: machine.name, why_not: Moves.why_not(machine.id)}
    end
    |> Enum.sort_by(&{&1.why_not != nil, String.downcase(&1.name)})
  end

  @impl true
  def handle_event("from", %{"from" => id}, socket), do: {:noreply, from(socket, id)}

  def handle_event("pick", params, socket) do
    picked = Enum.reject(List.wrap(params["picked"]), &(&1 == ""))

    {:noreply,
     assign(socket,
       picked: picked,
       to: params["to"] || socket.assigns.to,
       under: params["under"] || socket.assigns.under
     )}
  end

  # The summary, worked out on the machines: said while it is.
  def handle_event("look", params, socket) do
    picked = Enum.reject(List.wrap(params["picked"]), &(&1 == ""))
    to = params["to"]
    under = String.trim(params["under"] || "")
    socket = assign(socket, under: under)

    cond do
      picked == [] ->
        {:noreply, assign(socket, picked: picked, error: "Choose at least one agent.")}

      to in [nil, ""] ->
        {:noreply, assign(socket, picked: picked, error: "Choose the machine they go to.")}

      true ->
        {:noreply,
         socket
         |> assign(picked: picked, to: to, plan: nil, working: true, error: nil)
         |> start_async(:plan, fn -> Queue.plan(picked, to, under) end)}
    end
  end

  def handle_event("back", _params, socket),
    do: {:noreply, assign(socket, plan: nil, working: false, error: nil)}

  def handle_event("move", _params, %{assigns: %{plan: %{"ok" => true} = plan}} = socket) do
    case Queue.start(plan) do
      :ok -> {:noreply, socket |> assign(plan: nil, error: nil) |> load()}
      {:error, why} -> {:noreply, assign(socket, error: why)}
    end
  end

  def handle_event("move", _params, socket), do: {:noreply, socket}

  # An archived agent that moved is started there once it is brought back.
  def handle_event("unarchive", %{"agent" => id}, socket) do
    if Loopyard.id?(id), do: Agents.unarchive(id)
    {:noreply, load(socket)}
  end

  def handle_event("cancel", %{"agent" => id}, socket) do
    error =
      with true <- Loopyard.id?(id), {:error, why} <- Queue.cancel(id), do: why, else: (_ -> nil)

    {:noreply, socket |> assign(error: error) |> load()}
  end

  def handle_event("source_keep", %{"source" => id}, socket) do
    error = with {:error, why} <- Sources.keep(id), do: why, else: (_ -> nil)
    {:noreply, socket |> assign(error: error) |> load()}
  end

  def handle_event("source_remove", %{"source" => id}, socket) do
    error = with {:error, why} <- Sources.remove(id), do: why, else: (_ -> nil)
    {:noreply, socket |> assign(error: error) |> load()}
  end

  def handle_event("source_forget", %{"source" => id}, socket) do
    error = with {:error, why} <- Sources.forget(id), do: why, else: (_ -> nil)
    {:noreply, socket |> assign(error: error) |> load()}
  end

  def handle_event("clear", _params, socket) do
    Queue.clear()
    {:noreply, load(socket)}
  end

  @impl true
  def handle_async(:plan, {:ok, plan}, socket),
    do: {:noreply, assign(socket, plan: plan, working: false)}

  def handle_async(:plan, {:exit, _reason}, socket),
    do:
      {:noreply, assign(socket, working: false, error: "It could not be worked out. Try again.")}

  @impl true
  def handle_info(:look, socket), do: {:noreply, socket |> assign(looking: false) |> load()}
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        rows: if(assigns.from, do: rows(assigns.agents, assigns.from.id), else: []),
        targets: targets(assigns)
      )

    ~H"""
    <.sheet id="moves-sheet" title="Move agents" close={~p"/machines"} class="px-mid pb-apart">
      <p :if={@error} id="moves-error" role="alert" class={["pb-mid text-body", tone_class(:bad)]}>
        {@error}
      </p>

      <%!-- How it went, or is going: one line an agent. --%>
      <section :if={@queue} id="moves-queue" class="space-y-mid">
        <h2 class="text-body font-semibold">
          {if @queue["running"], do: "Moving to", else: "Moved to"} {@queue["to_name"]}
        </h2>
        <ul class="divide-y divide-black/5 dark:divide-white/10">
          <li
            :for={item <- @queue["items"]}
            data-agent={item["agent"]}
            data-state={item["state"]}
            class="grid grid-cols-[1.25rem_minmax(0,1fr)] items-baseline gap-x-near py-near"
          >
            <span class={[
              "flex size-5 items-center justify-center self-start rounded-full",
              item["state"] == "done" && [lamp_class(:good), "text-white"],
              item["state"] == "failed" && [lamp_class(:bad), "text-white"],
              item["state"] == "moving" && "bg-neutral-900 dark:bg-white"
            ]}>
              <.line_icon :if={item["state"] == "done"} name={:check} class="size-3" weight="3" />
              <.line_icon :if={item["state"] == "failed"} name={:cross} class="size-2.5" weight="3.4" />
              <span
                :if={item["state"] in ["waiting", "left"]}
                class={faint_class()}
                aria-hidden="true"
              >
                ·
              </span>
            </span>
            <span class="min-w-0">
              <%!-- The name and its line are one thing to tap. --%>
              <.link
                :if={!archived?(@agents, item["agent"])}
                navigate={~p"/agents/#{item["agent"]}"}
                data-shell="push"
                class="focus-ring block rounded-lg"
              >
                <span class="block truncate text-body font-semibold">{item["name"]}</span>
                <span class={["block break-words text-meta", quiet_class()]}>
                  {result_line(item, @queue)}
                </span>
              </.link>
              <span :if={archived?(@agents, item["agent"])} class="block">
                <span class="block truncate text-body font-semibold">{item["name"]}</span>
                <span class={["block break-words text-meta", quiet_class()]}>
                  {result_line(item, @queue)}
                  <span :if={item["state"] == "done"}>
                    It is archived, and nothing was started.
                  </span>
                </span>
              </span>
              <div :if={item["state"] == "moving" and @progress != nil}>
                <p :if={@progress.line} class={["break-words text-meta", quiet_class()]}>
                  {@progress.line}
                </p>
                <.how_far
                  :if={@progress.all}
                  all={@progress.all}
                  rate={@progress.rate}
                  left_ms={@progress.left_ms}
                />
              </div>
              <button
                :if={item["state"] in ["waiting", "moving"]}
                type="button"
                phx-click="cancel"
                phx-value-agent={item["agent"]}
                data-cancel={item["agent"]}
                class={[
                  "focus-ring inline-flex min-h-11 items-center rounded-full text-body",
                  quiet_class()
                ]}
              >
                {if item["state"] == "moving", do: "Cancel this move", else: "Leave it where it is"}
              </button>
              <button
                :if={archived?(@agents, item["agent"]) and item["state"] == "done"}
                type="button"
                phx-click="unarchive"
                phx-value-agent={item["agent"]}
                data-unarchive={item["agent"]}
                class={[
                  "focus-ring inline-flex min-h-11 items-center rounded-full text-body underline underline-offset-4",
                  hover_class()
                ]}
              >
                Bring it back
              </button>
            </span>
          </li>
        </ul>
        <div :if={!@queue["running"]} class="flex justify-end">
          <.button id="moves-clear" phx-click="clear">Put away</.button>
        </div>
      </section>

      <%!-- What moves left where the agents were. --%>
      <section
        :if={@sources != [] and @plan == nil and not @working}
        id="moves-sources"
        class={["pb-major", @queue && "pt-major"]}
      >
        <h2 class={["pb-near text-meta font-semibold", quiet_class()]}>Left behind</h2>
        <ul class="space-y-mid">
          <.source :for={source <- @sources} source={source} at="moves" named />
        </ul>
      </section>

      <%!-- 1. Where from. --%>
      <section :if={!@queue and @from == nil} id="moves-from" aria-label="Machines">
        <p class={["pb-mid text-body", soft_class()]}>
          Choose the machine to move agents from.
        </p>
        <ul class="divide-y divide-black/5 dark:divide-white/10">
          <li :for={machine <- @machines}>
            <button
              type="button"
              phx-click="from"
              phx-value-from={machine.id}
              class={[
                "focus-ring flex min-h-11 w-full items-center gap-mid py-near text-left",
                hover_class()
              ]}
            >
              <.line_icon name={:laptop} class="size-5 flex-none" />
              <span class="min-w-0 flex-1 truncate text-body font-semibold">{machine.name}</span>
              <span class={["text-meta tabular-nums", quiet_class()]}>
                {Enum.count(@agents, &(&1.machine_id == machine.id))} agents
              </span>
            </button>
          </li>
        </ul>
      </section>

      <%!-- 2. Which agents, and where to. --%>
      <form
        :if={!@queue and @from != nil and @plan == nil and not @working}
        id="moves-pick"
        phx-change="pick"
        phx-submit="look"
        class="space-y-major"
      >
        <div>
          <h2 class={["pb-minor text-meta font-semibold", quiet_class()]}>
            Agents on {@from.name}
          </h2>
          <p :if={@rows == []} id="moves-none" class="text-body">There are no agents on it.</p>
          <ul class="divide-y divide-black/5 dark:divide-white/10">
            <li :for={row <- @rows} data-agent={row.id}>
              <label class="flex min-h-11 cursor-pointer items-center gap-mid py-near">
                <input
                  type="checkbox"
                  name="picked[]"
                  value={row.id}
                  checked={row.id in @picked}
                  disabled={row.moving}
                  class="size-5 flex-none accent-brand-iris"
                />
                <span class="min-w-0 flex-1">
                  <span class="block truncate text-body font-semibold">{row.name}</span>
                  <span class={["literal block truncate text-meta", quiet_class()]}>{row.folder}</span>
                </span>
                <span :if={row.working} class={["flex-none text-meta", quiet_class()]}>Working</span>
                <span :if={row.archived} class={["flex-none text-meta", quiet_class()]}>Archived</span>
              </label>
            </li>
          </ul>
          <input type="hidden" name="picked[]" value="" />
        </div>
        <div :if={@rows != []}>
          <h2 class={["pb-minor text-meta font-semibold", quiet_class()]}>To</h2>
          <p :if={@targets == []} class="text-body">There is no other machine yet.</p>
          <ul class="divide-y divide-black/5 dark:divide-white/10">
            <li :for={machine <- @targets} data-machine={machine.id}>
              <label class={[
                "flex min-h-11 items-center gap-mid py-near",
                machine.why_not == nil && "cursor-pointer"
              ]}>
                <input
                  type="radio"
                  name="to"
                  value={machine.id}
                  checked={@to == machine.id}
                  disabled={machine.why_not != nil}
                  class="size-5 flex-none accent-brand-iris"
                />
                <span class="min-w-0 flex-1">
                  <span class={["block truncate text-body", machine.why_not && quiet_class()]}>
                    {machine.name}
                  </span>
                  <span :if={machine.why_not} class={["block text-meta", quiet_class()]}>
                    {machine.why_not}
                  </span>
                </span>
              </label>
            </li>
          </ul>
        </div>
        <div :if={@rows != [] and @targets != []}>
          <.field
            label="Into the folder"
            hint="Empty: each folder goes to the same path it has now. Otherwise each goes into this folder there, under its own name."
          >
            <.input name="under" value={@under} literal autocomplete="off" placeholder="~/Projects" />
          </.field>
        </div>
        <div :if={@rows != [] and @targets != []} class="flex justify-end">
          <.button type="submit" id="moves-look">See the move</.button>
        </div>
      </form>

      <p :if={@working} id="moves-working" role="status" class="text-body">
        Looking at each agent's folder on {@from.name}. Large folders take a moment to measure.
      </p>

      <%!-- 3. The move, all of it, before anything changes. --%>
      <section :if={!@queue and @plan} id="moves-summary" class="space-y-major">
        <ul class="divide-y divide-black/5 dark:divide-white/10">
          <li
            :for={item <- @plan["items"]}
            data-agent={item["agent"]}
            data-ok={to_string(item["ok"])}
            class="grid grid-cols-[1.25rem_minmax(0,1fr)_auto] items-baseline gap-x-near py-near"
          >
            <span class={[
              "flex size-5 items-center justify-center self-start rounded-full text-white",
              if(item["ok"], do: lamp_class(:good), else: lamp_class(:bad))
            ]}>
              <.line_icon :if={item["ok"]} name={:check} class="size-3" weight="3" />
              <.line_icon :if={!item["ok"]} name={:cross} class="size-2.5" weight="3.4" />
            </span>
            <span class="min-w-0">
              <span class="block truncate text-body font-semibold">{item["name"]}</span>
              <span
                :if={item["from_path"]}
                class={["literal block break-all text-meta", quiet_class()]}
              >
                {item["from_path"]} to {item["to_path"]}
              </span>
              <span :if={item["ride"] && item["ok"]} class={["block text-meta", quiet_class()]}>
                Shares its folder with {item["ride"]}: the folder goes once.
              </span>
              <span :if={!item["ok"]} class="block break-words text-meta font-semibold">
                Stays where it is. {item["said"]}
              </span>
            </span>
            <span class="text-body tabular-nums">
              {if item["ok"] and is_integer(item["bytes"]), do: Moves.size(item["bytes"])}
            </span>
          </li>
        </ul>
        <p id="moves-total" class={["text-body", not @plan["fits"] && "font-semibold"]}>
          {total_line(@plan)}
        </p>
        <p class={["text-body", soft_class()]}>
          They move one after another. The folder of each stays on {@from.name} until its agent
          has started on {@plan["to_name"]}, and for a day after.
        </p>
        <div class="flex items-center justify-between gap-major pt-mid">
          <button
            type="button"
            id="moves-back"
            phx-click="back"
            class={[
              "focus-ring inline-flex min-h-11 items-center rounded-full text-body",
              quiet_class()
            ]}
          >
            Cancel
          </button>
          <.button kind={:primary} id="moves-go" phx-click="move" disabled={@plan["ok"] != true}>
            Move
          </.button>
        </div>
      </section>
    </.sheet>
    """
  end

  defp total_line(plan) do
    count = Enum.count(plan["items"], & &1["ok"])
    agents = if count == 1, do: "1 agent", else: "#{count} agents"

    cond do
      count == 0 ->
        "None of them can be moved as things stand."

      not is_integer(plan["free"]) ->
        "#{agents}, #{Moves.size(plan["bytes"])} in all."

      plan["fits"] ->
        "#{agents}, #{Moves.size(plan["bytes"])} in all. #{Moves.size(plan["free"])} is free on #{plan["to_name"]}."

      true ->
        "They do not fit together: #{Moves.size(plan["bytes"])} in all, #{Moves.size(plan["free"])} free on #{plan["to_name"]}. Choose fewer."
    end
  end

  defp archived?(agents, id), do: Enum.any?(agents, &(&1.id == id and &1.archived))

  defp result_line(%{"looking" => true}, _queue), do: "Looking at both machines."
  defp result_line(%{"state" => "waiting"}, _queue), do: "Waiting its turn."
  defp result_line(%{"state" => "moving", "archived" => true}, _queue), do: "Moving now."
  defp result_line(%{"state" => "moving"}, _queue), do: "Moving now. Its page shows each step."
  defp result_line(%{"state" => "done"}, queue), do: "Continued on #{queue["to_name"]}."
  defp result_line(%{"state" => "failed", "said" => said}, _queue), do: "Not moved. #{said}"
  defp result_line(%{"said" => said}, _queue), do: "Left where it is. #{said}"
end
