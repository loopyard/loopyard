defmodule LoopyardWeb.AgentMoveLive do
  @moduledoc """
  Setting up a move of an agent to another machine (`Loopyard.Moves`): the
  one summary a person reads before pressing Move.

  First the machine: every other machine, those that cannot take it with
  why. Then the move as it would be, worked out on the two machines while
  the page says so: from where to where (the path there may be changed),
  what goes and how big it is against the room there, and what was looked
  at, a line each. A start folder that holds several projects lists them,
  the ones the agent worked in chosen. Nothing is changed until Move, and
  nothing can be changed after: the page then goes back to the agent,
  where the move's steps are shown as they happen.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.MoveParts

  alias Loopyard.{Agents, Machines, Moves}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} = agent ->
        if connected?(socket) do
          Agents.subscribe(id)
          Machines.subscribe()
        end

        socket =
          socket
          |> assign(id: id, agent: agent, page_title: "Continue on another machine")
          |> assign(to: nil, plan: nil, path: nil, chosen: nil, error: nil, working: false)
          |> machines()

        {:ok, choose(socket, params["to"])}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  # Every other machine, with why it cannot take the agent when it cannot.
  defp machines(socket) do
    agent = Agents.get(socket.assigns.id) || socket.assigns.agent
    from = Machines.get(agent.machine_id)

    rows =
      for %{machine: machine} <- Machines.list(), machine.id != agent.machine_id do
        %{id: machine.id, name: machine.name, why_not: Moves.why_not(machine.id)}
      end

    assign(socket,
      agent: agent,
      from: from,
      from_why_not: Moves.why_not(agent.machine_id),
      machines: Enum.sort_by(rows, &{&1.why_not != nil, String.downcase(&1.name)}),
      status: Agents.status(agent)
    )
  end

  defp choose(socket, to) when is_binary(to) do
    if Enum.any?(socket.assigns.machines, &(&1.id == to and &1.why_not == nil)),
      do: socket |> assign(to: to, path: nil, chosen: nil) |> plan(),
      else: socket
  end

  defp choose(socket, _to), do: socket

  # Worked out on the two machines, which takes as long as measuring the
  # folder does: the page says it is being done, and shows it when it is.
  defp plan(%{assigns: %{to: to, id: id, path: path, chosen: chosen}} = socket) do
    if connected?(socket) do
      opts = %{} |> put("path", path) |> put("chosen", chosen)

      socket
      |> assign(plan: nil, working: true, error: nil)
      |> start_async(:plan, fn -> Agents.move_plan(id, to, opts) end)
    else
      assign(socket, working: true)
    end
  end

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)

  @impl true
  def handle_async(:plan, {:ok, plan}, socket),
    do: {:noreply, assign(socket, plan: plan, working: false)}

  def handle_async(:plan, {:exit, _reason}, socket),
    do:
      {:noreply,
       assign(socket,
         working: false,
         plan: %{"ok" => false, "problem" => "It could not be worked out. Try again."}
       )}

  @impl true
  def handle_event("to", %{"to" => to}, socket), do: {:noreply, choose(socket, to)}

  def handle_event("back", _params, socket),
    do: {:noreply, assign(socket, to: nil, plan: nil, working: false, path: nil, chosen: nil)}

  # Another path on the new machine: looked at again there.
  def handle_event("path", %{"path" => path}, socket),
    do: {:noreply, socket |> assign(path: String.trim(path)) |> plan()}

  def handle_event("choose", params, socket),
    do: {:noreply, socket |> assign(chosen: List.wrap(params["chosen"])) |> plan()}

  def handle_event("move", _params, %{assigns: %{plan: %{"ok" => true} = plan}} = socket) do
    case Agents.move_machine(socket.assigns.id, plan, :drain) do
      :ok ->
        {:noreply, Hyperkit.Shell.close(socket, ~p"/agents/#{socket.assigns.id}")}

      {:error, why} ->
        {:noreply, assign(socket, error: why)}
    end
  end

  def handle_event("move", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info(_changed, socket), do: {:noreply, machines(socket)}

  defp chosen_machine(assigns), do: Enum.find(assigns.machines, &(&1.id == assigns.to))

  @impl true
  def render(assigns) do
    assigns = assign(assigns, target: chosen_machine(assigns))

    ~H"""
    <.sheet
      id="move-sheet"
      title="Continue on another machine"
      close={~p"/agents/#{@id}"}
      class="px-mid pb-apart"
    >
      <p :if={@error} id="move-error" role="alert" class={["pb-mid text-body", tone_class(:bad)]}>
        {@error}
      </p>

      <%!-- A move already under way is watched on the agent's page. --%>
      <div :if={@status[:moving_machine]} id="move-under-way" class="space-y-mid">
        <p class="text-body">A move of {@agent.name} is under way.</p>
        <.text_link navigate={~p"/agents/#{@id}"}>See how far it has got</.text_link>
      </div>

      <div :if={!@status[:moving_machine] and @from_why_not} id="move-from-cannot" class="text-body">
        {@from.name}, where {@agent.name} is, cannot send it now. {@from_why_not}
      </div>

      <%!-- 1. Which machine. --%>
      <section
        :if={!@status[:moving_machine] and !@from_why_not and @to == nil}
        id="move-machines"
        aria-label="Machines"
      >
        <p class={["pb-mid text-body", soft_class()]}>
          {@agent.name} is on {@from.name}. Its folder is copied to the machine you choose, as it
          is, and it carries on there. The folder on {@from.name} stays until {@agent.name} has
          started there, and for a day after.
        </p>
        <p :if={@machines == []} id="move-no-machines" class="text-body">
          There is no other machine yet.
          <.text_link navigate={~p"/machines"}>Add a machine</.text_link>
        </p>
        <ul class="divide-y divide-black/5 dark:divide-white/10">
          <li :for={machine <- @machines} data-machine={machine.id}>
            <button
              :if={machine.why_not == nil}
              type="button"
              phx-click="to"
              phx-value-to={machine.id}
              class={[
                "focus-ring flex min-h-11 w-full items-center gap-mid py-near text-left",
                hover_class()
              ]}
            >
              <.line_icon name={:laptop} class="size-5 flex-none" />
              <span class="min-w-0 flex-1 truncate text-body font-semibold">{machine.name}</span>
              <span class={faint_class()} aria-hidden="true">›</span>
            </button>
            <div :if={machine.why_not} class="flex min-h-11 items-center gap-mid py-near">
              <.line_icon name={:laptop} class={["size-5 flex-none", faint_class()]} />
              <span class="min-w-0 flex-1">
                <span class={["block truncate text-body", quiet_class()]}>{machine.name}</span>
                <span class={["block text-meta", quiet_class()]}>{machine.why_not}</span>
              </span>
            </div>
          </li>
        </ul>
      </section>

      <p
        :if={!@status[:moving_machine] and !@from_why_not and @to == nil and @from}
        class="pt-major text-meta"
      >
        <.text_link id="move-several" navigate={~p"/moves?from=#{@from.id}"} data-shell="sheet">
          Move several agents at once
        </.text_link>
      </p>

      <%!-- 2. The move as it would be. --%>
      <section :if={!@status[:moving_machine] and @to != nil} id="move-summary" class="space-y-major">
        <p :if={@working} id="move-working" role="status" class="text-body">
          Looking at the folder on {@from.name} and at {@target && @target.name}. A large folder
          takes a moment to measure.
        </p>

        <p
          :if={@plan && @plan["problem"]}
          id="move-problem"
          role="status"
          class="text-body font-semibold"
        >
          {@plan["problem"]}
        </p>

        <div :if={@plan && !@plan["problem"]} class="space-y-major">
          <dl class="space-y-mid">
            <div>
              <dt class={["text-meta font-semibold", quiet_class()]}>From</dt>
              <dd class="text-body">
                {@plan["from_name"]}
                <span class="literal block break-all">{@plan["from_path"]}</span>
              </dd>
            </div>
            <div>
              <dt class={["text-meta font-semibold", quiet_class()]}>To</dt>
              <dd class="text-body">
                {@plan["to_name"]}
                <form id="move-path" phx-submit="path" class="flex items-center gap-near pt-minor">
                  <.input
                    name="path"
                    value={@plan["to_path"]}
                    literal
                    aria-label={"The folder on " <> @plan["to_name"]}
                    autocomplete="off"
                    class="min-w-0 flex-1"
                  />
                  <.button type="submit" id="move-path-check">Check</.button>
                </form>
              </dd>
            </div>
          </dl>

          <div id="move-goes">
            <h2 class={["pb-minor text-meta font-semibold", quiet_class()]}>What goes</h2>
            <%!-- One project: a line. Several: each, to choose from. --%>
            <p :if={@plan["one"]} class="text-body">
              The folder, whole, as it is: {Moves.size(@plan["bytes"])} in {@plan["files"]} files.
            </p>
            <form :if={!@plan["one"]} id="move-projects" phx-change="choose">
              <p class={["pb-near text-body", soft_class()]}>
                This folder holds several projects. The ones {@agent.name} worked in are chosen;
                the files directly in it go along.
              </p>
              <ul class="divide-y divide-black/5 dark:divide-white/10">
                <li :for={unit <- @plan["units"]} data-project={unit["path"]}>
                  <label class="flex min-h-11 cursor-pointer items-center gap-mid py-near">
                    <input
                      type="checkbox"
                      name="chosen[]"
                      value={unit["path"]}
                      checked={unit["chosen"]}
                      class="size-5 flex-none accent-brand-iris"
                    />
                    <span class="min-w-0 flex-1">
                      <span class="literal block truncate text-body">{unit["path"]}</span>
                      <span class={["block text-meta", quiet_class()]}>
                        {project_line(unit, @agent.name, @plan["from_name"])}
                      </span>
                    </span>
                    <span class="flex-none text-body tabular-nums">{Moves.size(unit["bytes"])}</span>
                  </label>
                </li>
              </ul>
              <input type="hidden" name="chosen[]" value="" />
              <p class="pt-near text-body">
                {Moves.size(@plan["bytes"])} in {@plan["files"]} files to move.
              </p>
            </form>
          </div>

          <div>
            <h2 class={["pb-minor text-meta font-semibold", quiet_class()]}>Checked</h2>
            <.move_checks checks={@plan["checks"]} />
          </div>

          <p
            :if={@status.phase == :working}
            id="move-working-note"
            class={["text-body", soft_class()]}
          >
            {@agent.name} is working: it is first asked to come to a stopping place and note where
            it is, then stopped.
          </p>
        </div>

        <%!-- Move, and far from it the way out. --%>
        <div class="flex items-center justify-between gap-major pt-mid">
          <button
            type="button"
            id="move-other-machine"
            phx-click="back"
            class={[
              "focus-ring inline-flex min-h-11 items-center rounded-full text-body",
              quiet_class()
            ]}
          >
            Cancel
          </button>
          <.button
            kind={:primary}
            id="move-go"
            phx-click="move"
            disabled={!(@plan && @plan["ok"] == true)}
          >
            Move
          </.button>
        </div>
      </section>
    </.sheet>
    """
  end

  defp project_line(unit, agent, from) do
    [
      case unit["git"] do
        "worktree" -> "A worktree"
        "repository" -> "A repository"
        _ -> "A folder"
      end,
      if(unit["wrote"], do: "#{agent} worked here"),
      if(unit["others"] != [],
        do: "#{Enum.join(unit["others"], ", ")} works here too and stays on #{from}"
      ),
      if(unit["over"], do: "still there from before, so only what differs is sent"),
      if(unit["taken"], do: "already there, never written over")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end
end
