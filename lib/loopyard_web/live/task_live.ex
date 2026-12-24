defmodule LoopyardWeb.TaskLive do
  @moduledoc """
  One sub-agent or background command of an agent, at its own address: what
  it was asked, what it did, how it ended. To be left open in a window of its
  own, or sent to someone following along. It reads like a turn does
  (`LoopyardWeb.TurnLive`): written out, opened on its end and kept to it as
  it goes on; a command's output is its block, the newest line last.

  It is a reading of the agent's conversation (`Loopyard.Agents.task/2`) and
  follows the same messages the agent's own page does; nothing is kept for it.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.{Agents, Inference.Reader}

  @peek_ms 2_000

  @impl true
  def mount(%{"task" => tool} = params, _session, socket) do
    {id, base, token} = whose(params)

    with true <- is_binary(id),
         true <- tool =~ ~r/\A[A-Za-z0-9_-]{1,128}\z/,
         %{agent: %{archived: false}, head: _} = view <- Agents.task(id, tool) do
      if connected?(socket) do
        Agents.subscribe(id)
        send(self(), :peek)
      end

      {:ok,
       socket
       |> assign(
         id: id,
         base: base,
         token: token,
         tool: tool,
         agent: view.agent,
         session: view.session,
         output: nil
       )
       |> assign(timer: nil, app: LoopyardWeb.Shell.app?(socket))
       # The app shows a picture itself; a browser opens the picture file.
       |> assign(pictures: if(LoopyardWeb.Shell.app?(socket), do: "preview"))
       |> head(view.head)
       |> stream_configure(:items, dom_id: &dom_id/1)
       |> stream(:items, Enum.map(view.items, &flat(&1, token)))}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That is not something this agent ran.")
         |> push_navigate(to: base)}
    end
  end

  # Whose task this is, and the address its pages hang off: the owner's
  # (`/agents/<id>`) or a watch link's (`/watch/<token>`), which shows the
  # same thing to someone who can only look.
  defp whose(%{"token" => token}) do
    case Agents.watched(token) do
      %{id: id} -> {id, "/watch/" <> token, token}
      nil -> {nil, "/watch/" <> URI.encode_www_form(token), token}
    end
  end

  defp whose(%{"id" => id}) do
    if Loopyard.id?(id) && Agents.get(id), do: {id, "/agents/" <> id, nil}, else: {nil, "/", nil}
  end

  defp head(socket, head) do
    {word, _tone} = task_words(head.task)
    assign(socket, head: head, page_title: "#{title(head)} · #{word}")
  end

  # On its own page a sub-agent's work is not set in under anything.
  defp flat(item, token), do: Map.merge(item, %{parent: nil, answer_in_chat: is_nil(token)})

  @impl true
  def handle_info({:agent_items, _id, items}, socket) do
    %{tool: tool, head: head} = socket.assigns

    {:noreply,
     Enum.reduce(items, socket, fn
       %{id: "t:" <> ^tool, task: %{}} = item, socket ->
         # What it printed last is read once more when it ends, and its file
         # may only now be known.
         if going?(socket.assigns.head) != going?(item) or
              socket.assigns.head.task[:output_file] != item.task[:output_file],
            do: send(self(), :peek)

         head(socket, item)

       item, socket ->
         if Reader.part_of?(item, tool, head.task),
           do: stream_insert(socket, :items, flat(item, socket.assigns.token)),
           else: socket
     end)}
  end

  # The agent changed. A watch link that was ended stops working here too.
  def handle_info({:agent_view, id}, socket) do
    %{token: token, base: base} = socket.assigns

    case Agents.get(id) do
      %{archived: false} = agent when token == nil ->
        {:noreply, assign(socket, agent: agent, session: Agents.summary(id).session)}

      _ when token == nil ->
        {:noreply, Hyperkit.Shell.close(socket)}

      _ ->
        case Agents.watched(token) do
          %{id: ^id} = agent -> {:noreply, assign(socket, agent: agent)}
          # Ended by its owner: this page stops here, on the server, and is
          # not asked to leave (`close`), which a browser could ignore and
          # go on being sent the agent's work.
          _ -> {:noreply, socket |> push_navigate(to: base)}
        end
    end
  end

  # A background command's output is read from its machine every two
  # seconds while it runs and someone has this page open.
  def handle_info(:peek, socket) do
    %{id: id, tool: tool, head: head} = socket.assigns
    if socket.assigns.timer, do: Process.cancel_timer(socket.assigns.timer)

    timer =
      if :background in socket.assigns.session.features and is_binary(head.task[:output_file]) and
           head.task[:incarnation] == socket.assigns.agent.incarnation do
        Agents.peek(id, tool)
        if going?(head), do: Process.send_after(self(), :peek, @peek_ms)
      end

    {:noreply, assign(socket, timer: timer)}
  end

  def handle_info({:task_output, tool, tail}, %{assigns: %{tool: tool}} = socket)
      when is_binary(tail),
      do: {:noreply, assign(socket, output: plain(tail))}

  # Its agent was archived: nothing here is of anything now.
  def handle_info({:agent_archived, _id}, socket),
    do: {:noreply, Hyperkit.Shell.close(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp going?(%{task: %{status: status}}), do: status in ["running", "pending"]

  # Watch links share the task renderer. Only the signed-in owner's view
  # mounts a component that can receive an event.
  defmodule StopTask do
    use Phoenix.LiveComponent
    import LoopyardWeb.UI, only: [button: 1]

    @impl true
    def render(assigns) do
      ~H"""
      <div id={@id}>
        <.button phx-click="stop_task" phx-target={@myself} phx-value-generation={@generation}>Stop task</.button>
        <p :if={assigns[:error]} role="alert" class="pt-near text-meta">{@error}</p>
      </div>
      """
    end

    @impl true
    def handle_event("stop_task", %{"generation" => generation}, socket) do
      case Loopyard.Agents.stop_task(socket.assigns.agent_id, socket.assigns.tool, generation) do
        :ok -> {:noreply, socket}
        {:error, why} -> {:noreply, assign(socket, error: why)}
      end
    end
  end

  # Colour and cursor codes mean nothing on a page.
  defp plain(text), do: String.replace(text, ~r/\e\[[0-9;?]*[A-Za-z]/, "")

  # --- wording ---

  defp title(%{task: %{description: text}}) when is_binary(text) and text != "",
    do: text |> String.split("\n") |> hd() |> String.slice(0, 80)

  defp title(%{task: task}), do: task_kind(task)

  defp facts(agent, %{task: task}) do
    [
      agent.name,
      if(task.agent, do: task[:type] || "sub-agent", else: "background command"),
      timing(task),
      tokens(task[:usage]),
      tool_uses(task[:usage])
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp timing(%{at: at, ended: ended}) when is_integer(at) and is_integer(ended),
    do: "took #{lasting(div(ended - at, 1000))}"

  defp timing(%{at: at}) when is_integer(at), do: "started #{ago(at)}"
  defp timing(_), do: nil

  defp tokens(%{"total_tokens" => n}) when is_integer(n), do: "#{count(n)} tokens"
  defp tokens(_), do: nil

  defp tool_uses(%{"tool_uses" => 1}), do: "1 tool call"
  defp tool_uses(%{"tool_uses" => n}) when is_integer(n) and n > 1, do: "#{n} tool calls"
  defp tool_uses(_), do: nil

  # The machine and folder a command runs in, and the file it writes to.
  defp where(agent, %{task: task}) do
    machine = agent.machine_id && Loopyard.Machines.get(agent.machine_id)

    [
      {"Machine", machine && machine.name},
      {"Folder", agent.folder, :literal},
      {"Started", is_integer(task[:at]) && ago(task.at)},
      {"Writes to", task[:output_file], :literal}
    ]
  end

  # What a sub-agent was asked.
  defp asked(%{task: %{prompt: prompt}}) when is_binary(prompt) and prompt != "", do: prompt
  defp asked(%{input: %{"prompt" => prompt}}) when is_binary(prompt), do: prompt
  defp asked(%{task: task}), do: task[:description] || ""

  # A command as a terminal shows it (`Chat.Book`): its line, and what it
  # has printed so far, read from its machine.
  defp terminal(head, output) do
    command =
      case head do
        %{input: %{"command" => command}} when is_binary(command) -> command
        %{task: task} -> task[:description] || ""
      end

    %{
      id: head.id,
      name: "Bash",
      input: %{"command" => command},
      output: output,
      images: [],
      status:
        case head.task[:status] do
          status when status in ["running", "pending"] -> :running
          status when status in ["failed", "killed", "error"] -> :error
          _ -> :ok
        end
    }
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- The task alone (`window`). --%>
    <.window
      app={@app}
      back={@base}
      back_label={"Back to " <> @agent.name}
      title={title(@head)}
      facts={facts(@agent, @head)}
      flash={@flash}
    >
      <:status>
        <% {label, tone} = task_words(@head.task) %>
        <.state label={label} tone={tone} />
      </:status>
      <.section
        :if={
          is_nil(@token) and
            Loopyard.Inference.Tasks.stoppable?(@head.task, @session, @agent.incarnation)
        }
        gutter
      >
        <.live_component
          module={StopTask}
          id="stop-task"
          agent_id={@id}
          tool={@tool}
          generation={@session.token}
        />
      </.section>
      <.section :if={@head.task.agent} gutter label="Asked">
        <p class="whitespace-pre-wrap break-words text-body">{asked(@head)}</p>
      </.section>
      <%!-- Where a command runs, for its owner only: a watch link shows
      what happened, never where on whose machine. --%>
      <.section :if={@token == nil and !@head.task.agent} gutter label="Where it runs">
        <.facts facts={where(@agent, @head)} />
      </.section>
      <.section gutter label={if @head.task.agent, do: "What it did", else: "Checks on it"}>
        <.items
          id="items"
          items={@streams.items}
          base={@base}
          watching={true}
          pictures={@pictures}
        >
          {if @head.task.agent,
            do: "Nothing yet.",
            else: "The agent has not looked at it since it started."}
        </.items>
      </.section>
      <%!-- The command and what it printed, last: what grows is at the end,
      where the page keeps to. --%>
      <.section :if={!@head.task.agent} gutter label="Output">
        <LoopyardWeb.Chat.Book.tool item={terminal(@head, @output)} head={false} />
        <.note :if={@output in [nil, ""]} small quiet class="pt-near">
          {if going?(@head), do: "Nothing printed yet.", else: "Nothing it printed was kept."}
        </.note>
      </.section>
      <%!-- A sub-agent ends with its own last words, already above. --%>
      <.section
        :if={(!@head.task.agent or @head.task.status == "failed") and is_binary(@head.task[:summary])}
        gutter
        label="How it ended"
      >
        <p class="whitespace-pre-wrap break-words text-body">{@head.task.summary}</p>
      </.section>
      <.section :if={@head.output not in [nil, ""]} gutter label="Reported back">
        <%!-- A sub-agent's hand-back repeats its last words inside the harness's own wrapping. --%>
        <details :if={@head.task.agent} class={["text-meta", quiet_class()]}>
          <summary class="focus-ring inline-flex min-h-11 cursor-pointer items-center">
            What the parent agent received
          </summary>
          <p class="whitespace-pre-wrap break-words pb-near">{@head.output}</p>
        </details>
        <p
          :if={!@head.task.agent}
          class={["literal whitespace-pre-wrap break-words text-meta", soft_class()]}
          phx-no-format
        >{@head.output}</p>
      </.section>
    </.window>
    """
  end
end
