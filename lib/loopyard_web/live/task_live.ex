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

  @impl true
  def mount(%{"id" => id, "task" => tool}, _session, socket) do
    with true <- Loopyard.id?(id),
         true <- tool =~ ~r/\A[A-Za-z0-9_-]{1,128}\z/,
         %{agent: %{archived: false}, head: _} = view <- Agents.task(id, tool) do
      if connected?(socket), do: Agents.subscribe(id)

      {:ok,
       socket
       # Something still going is followed; something over is read from the top.
       |> assign(id: id, tool: tool, agent: view.agent)
       |> assign(follow: view.head.task.status in ["running", "pending"])
       |> head(view.head)
       |> stream_configure(:items, dom_id: &dom_id/1)
       |> stream(:items, Enum.map(view.items, &flat/1))}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That is not something this agent ran.")
         |> push_navigate(
           to: if(Loopyard.id?(id) && Agents.get(id), do: ~p"/agents/#{id}", else: ~p"/")
         )}
    end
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
         head(socket, item)

       item, socket ->
         if Reader.part_of?(item, tool, head.task),
           do: stream_insert(socket, :items, flat(item)),
           else: socket
     end)}
  end

  def handle_info({:agent_view, id}, socket) do
    case Agents.get(id) do
      %{archived: false} = agent -> {:noreply, assign(socket, agent: agent)}
      _ -> {:noreply, push_navigate(socket, to: ~p"/")}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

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

  # What it was asked: a sub-agent's prompt, a command's line.
  defp asked(%{task: %{prompt: prompt}}) when is_binary(prompt) and prompt != "", do: prompt
  defp asked(%{input: %{"prompt" => prompt}}) when is_binary(prompt), do: prompt
  defp asked(%{input: %{"command" => command}}) when is_binary(command), do: "$ " <> command
  defp asked(%{task: task}), do: task[:description] || ""

  @impl true
  def render(assigns) do
    ~H"""
    <.focus
      back={~p"/agents/#{@id}"}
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
      <.part label="Asked">
        <p :if={@head.task.agent} class="whitespace-pre-wrap break-words text-body">{asked(@head)}</p>
        <pre
          :if={!@head.task.agent}
          class="max-h-64 overflow-auto whitespace-pre-wrap break-words font-mono text-meta"
        >{asked(@head)}</pre>
      </.part>
      <.part label={if @head.task.agent, do: "What it did", else: "Claude's checks on it"}>
        <.items id="items" items={@streams.items} agent_id={@id}>
          {if @head.task.agent,
            do: "Nothing yet.",
            else: "Claude has not looked at it since it started."}
        </.items>
      </.part>
      <%!-- A sub-agent ends with its own last words, already above. --%>
      <.part :if={!@head.task.agent and is_binary(@head.task[:summary])} label="How it ended">
        <p class="whitespace-pre-wrap break-words text-body">{@head.task.summary}</p>
      </.part>
      <.part :if={@head.output not in [nil, ""]} label="Claude was told">
        <%!-- A sub-agent's hand-back repeats its last words inside the harness's own wrapping. --%>
        <details :if={@head.task.agent} class="text-meta text-neutral-500 dark:text-neutral-400">
          <summary class="focus-ring inline-flex min-h-11 cursor-pointer items-center">
            The hand-back, as Claude received it
          </summary>
          <p class="whitespace-pre-wrap break-words pb-2">{@head.output}</p>
        </details>
        <pre
          :if={!@head.task.agent}
          class="max-h-96 overflow-auto whitespace-pre-wrap break-words font-mono text-meta"
        >{@head.output}</pre>
      </.part>
    </.focus>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  # A labelled part of the page. The label and what is under it share one edge.
  defp part(assigns) do
    ~H"""
    <section class="pt-8 first:pt-0">
      <.group_label label={@label} />
      <div class="px-3">{render_slot(@inner_block)}</div>
    </section>
    """
  end
end
