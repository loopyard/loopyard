defmodule LoopyardWeb.TaskLive do
  @moduledoc """
  One sub-agent or background command of an agent, at its own address: what
  it was asked, what it did, how it ended. To be left open in a window of its
  own, or sent to someone following along.

  It is a reading of the agent's conversation (`Loopyard.Agents.task/2`) and
  follows the same messages the agent's own page does; nothing is kept for it.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.{Agents, Claude.Reader}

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
       # Something still going is followed; something over is read from the top.
       |> assign(id: id, base: base, token: token, tool: tool, agent: view.agent, output: nil)
       |> assign(follow: going?(view.head), timer: nil)
       # What each step was given and gave back is shown here unless folded:
       # this page is for reading what was done.
       |> assign(open: params["steps"] != "folded")
       # The app opens a picture in a window of its own; a browser opens the
       # picture itself.
       |> assign(pictures: if(LoopyardWeb.Shell.app?(socket), do: "window"))
       |> head(view.head)
       |> stream_configure(:items, dom_id: &dom_id/1)
       |> stream(:items, Enum.map(view.items, &flat/1))}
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
  defp flat(item), do: Map.put(item, :parent, nil)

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
           do: stream_insert(socket, :items, flat(item)),
           else: socket
     end)}
  end

  # The agent changed. A watch link that was ended stops working here too.
  def handle_info({:agent_view, id}, socket) do
    %{token: token, base: base} = socket.assigns

    case Agents.get(id) do
      %{archived: false} = agent when token == nil ->
        {:noreply, assign(socket, agent: agent)}

      _ when token == nil ->
        {:noreply, push_navigate(socket, to: ~p"/")}

      _ ->
        case Agents.watched(token) do
          %{id: ^id} = agent -> {:noreply, assign(socket, agent: agent)}
          _ -> {:noreply, push_navigate(socket, to: base)}
        end
    end
  end

  # A background command's output is read from its machine every two
  # seconds while it runs and someone has this page open.
  def handle_info(:peek, socket) do
    %{id: id, tool: tool, head: head} = socket.assigns
    if socket.assigns.timer, do: Process.cancel_timer(socket.assigns.timer)

    timer =
      if is_binary(head.task[:output_file]) do
        Agents.peek(id, tool)
        if going?(head), do: Process.send_after(self(), :peek, @peek_ms)
      end

    {:noreply, assign(socket, timer: timer)}
  end

  def handle_info({:task_output, tool, tail}, %{assigns: %{tool: tool}} = socket)
      when is_binary(tail),
      do: {:noreply, assign(socket, output: plain(tail))}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp going?(%{task: %{status: status}}), do: status in ["running", "pending"]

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

  # What it was asked: a sub-agent's prompt, a command's line.
  defp asked(%{task: %{prompt: prompt}}) when is_binary(prompt) and prompt != "", do: prompt
  defp asked(%{input: %{"prompt" => prompt}}) when is_binary(prompt), do: prompt
  defp asked(%{input: %{"command" => command}}) when is_binary(command), do: "$ " <> command
  defp asked(%{task: task}), do: task[:description] || ""

  # Shown or folded is an option of the address (`?steps=folded`), so the page
  # takes no event: someone watching by a link has the same choice and can
  # change nothing but what they see.
  @impl true
  def handle_params(params, _uri, socket) do
    open = params["steps"] != "folded"

    if open == socket.assigns[:open] or not Map.has_key?(socket.assigns, :tool) do
      {:noreply, socket}
    else
      %{id: id, tool: tool} = socket.assigns

      items =
        case Agents.task(id, tool) do
          %{items: items} -> Enum.map(items, &flat/1)
          _ -> []
        end

      {:noreply, socket |> assign(open: open) |> stream(:items, items, reset: true)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Where the conversation sits, beside the same left column: a step of
    the agent's, not another place. Someone watching by a link has no column. --%>
    <.focus
      socket={@token == nil && @socket}
      panes={assigns[:panes] == true}
      me={assigns[:person]}
      current={@id}
      present={@token == nil && "sheet"}
      back={@base}
      back_label={"Back to " <> @agent.name}
      title={title(@head)}
      facts={facts(@agent, @head)}
      follow={@follow}
      flash={@flash}
    >
      <:status>
        <% {label, tone} = task_words(@head.task) %>
        <.state label={label} tone={tone} />
      </:status>
      <.section gutter label="Asked">
        <p :if={@head.task.agent} class="whitespace-pre-wrap break-words text-body">{asked(@head)}</p>
        <.code :if={!@head.task.agent} kind={:bare} max={:mid} text={asked(@head)} />
      </.section>
      <.section :if={@output} gutter label="Output">
        <.note :if={@output == ""} quiet>Nothing printed yet.</.note>
        <%!-- Not a box that scrolls by itself: the page follows the newest line. --%>
        <.code :if={@output != ""} id="output" kind={:output} text={@output} />
      </.section>
      <%!-- Where a command runs, for its owner only: a watch link shows
      what happened, never where on whose machine. --%>
      <.section :if={@token == nil and !@head.task.agent} gutter label="Where it runs">
        <.facts facts={where(@agent, @head)} />
      </.section>
      <.section gutter label={if @head.task.agent, do: "What it did", else: "Claude's checks on it"}>
        <p class="pb-mid text-meta">
          <.link
            id="open-steps"
            patch={"#{@base}/tasks/#{@tool}" <> if(@open, do: "?steps=folded", else: "")}
            class={[
              "focus-ring inline-flex min-h-11 items-center rounded md:min-h-8",
              quiet_class(),
              "hover:underline"
            ]}
          >
            {if @open, do: "Fold what each step gave back", else: "Show what each step gave back"}
          </.link>
        </p>
        <.items
          id="items"
          items={@streams.items}
          base={@base}
          watching={@token != nil}
          open={@open}
          pictures={@pictures}
        >
          {if @head.task.agent,
            do: "Nothing yet.",
            else: "Claude has not looked at it since it started."}
        </.items>
      </.section>
      <%!-- A sub-agent ends with its own last words, already above. --%>
      <.section
        :if={!@head.task.agent and is_binary(@head.task[:summary])}
        gutter
        label="How it ended"
      >
        <p class="whitespace-pre-wrap break-words text-body">{@head.task.summary}</p>
      </.section>
      <.section :if={@head.output not in [nil, ""]} gutter label="Claude was told">
        <%!-- A sub-agent's hand-back repeats its last words inside the harness's own wrapping. --%>
        <details :if={@head.task.agent} class={["text-meta", quiet_class()]}>
          <summary class="focus-ring inline-flex min-h-11 cursor-pointer items-center">
            The hand-back, as Claude received it
          </summary>
          <p class="whitespace-pre-wrap break-words pb-near">{@head.output}</p>
        </details>
        <.code :if={!@head.task.agent} kind={:bare} max={:tall} text={@head.output} />
      </.section>
    </.focus>
    """
  end
end
