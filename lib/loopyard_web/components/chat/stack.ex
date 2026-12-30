defmodule LoopyardWeb.Chat.Stack do
  @moduledoc """
  A run of Claude's steps as one line. Between what is said, Claude thinks
  and uses tools, often many in a row; in the conversation that run is one
  item, a stack, which counts what was done ("Ran 5 commands, edited 2
  files") and says what is running now. The steps themselves are in the
  turn's own view, which the line opens.

  A stack keeps only what its line needs of each step (its name, how it
  stands, its one-line gist, its images and its task), so a page holds no
  tool's output for the sake of a count.
  """
  alias LoopyardWeb.Chat
  alias LoopyardWeb.Chat.Tools

  @doc """
  Whether an item is a step: something Claude did, not something said. A
  picture it attached is one, so that eight of them are one grid with what
  else the run made, and one it had already shown there is not shown twice.
  """
  def stackable?(%{kind: :note, attachment: _, images: [_ | _]}), do: true
  def stackable?(%{kind: kind}), do: kind in [:tool, :thinking]

  @doc """
  Items as the conversation shows them: each run of steps one stack.
  Returns `{shown, stacks, in_stack, last}`: the stacks by id, which stack
  each step is in, and the id of the stack the items end on, if they do.
  """
  def fold(items) do
    shown =
      items
      |> Enum.reduce([], fn item, shown ->
        case {stackable?(item), shown} do
          {true, [%{kind: :stack} = stack | rest]} -> [put(stack, item) | rest]
          {true, _} -> [new(item) | shown]
          _ -> [item | shown]
        end
      end)
      |> Enum.reverse()

    stacks = for %{kind: :stack} = stack <- shown, into: %{}, do: {stack.id, stack}
    in_stack = for {id, stack} <- stacks, step <- stack.steps, into: %{}, do: {step.id, id}

    last =
      case List.last(shown) do
        %{kind: :stack, id: id} -> id
        _ -> nil
      end

    {shown, stacks, in_stack, last}
  end

  @doc "A stack begun by one step."
  def new(item) do
    %{
      kind: :stack,
      id: "s:" <> item.id,
      key: String.replace_prefix(Chat.dom_id(item), "i-", ""),
      steps: [step(item)]
    }
  end

  @doc "A stack with a step added, or the step it already had brought up to date."
  def put(%{steps: steps} = stack, item) do
    step = step(item)

    steps =
      if Enum.any?(steps, &(&1.id == step.id)),
        do: Enum.map(steps, &if(&1.id == step.id, do: step, else: &1)),
        else: steps ++ [step]

    %{stack | steps: steps}
  end

  defp step(%{kind: :tool} = item) do
    %{
      id: item.id,
      tool: item.name,
      name: Tools.name(item),
      gist: Tools.gist(item),
      literal: Tools.literal_gist?(item),
      status: item.status,
      images: item[:images] || [],
      task: item[:task]
    }
  end

  defp step(%{kind: :note, images: images} = item),
    do: %{id: item.id, tool: "attached", status: :ok, images: images, task: nil}

  defp step(item), do: %{id: item.id, tool: nil, status: :ok, images: [], task: nil}

  @doc "How the stack stands: running while any step is, in error if one failed."
  def status(%{steps: steps}) do
    states = Enum.map(steps, & &1.status)

    cond do
      :running in states -> :running
      :error in states -> :error
      true -> :ok
    end
  end

  @doc "What was done, counted by kind, in the order it is usually done."
  def summary(%{steps: steps}) do
    {failed, other} = steps |> Enum.filter(& &1.tool) |> Enum.split_with(&(&1.status == :error))
    counts = Enum.frequencies_by(other, &sort(&1.tool))
    # Pictures attached say so themselves; the calls that did it need not.
    counts = if counts[:attached], do: Map.delete(counts, :attach), else: counts
    commands = Enum.filter(other, &(sort(&1.tool) == :command))
    # None has ended yet (or is allowed yet): not said as done.
    ran = if Enum.all?(commands, &(&1.status == :running)), do: "running", else: "ran"

    words =
      for {sort, one, many} <- [
            {:command, ran <> " 1 command", ran <> " %d commands"},
            {:read, "read 1 file", "read %d files"},
            {:search, "searched once", "searched %d times"},
            {:edit, "edited 1 file", "edited %d files"},
            {:agent, "started 1 agent", "started %d agents"},
            {:attached, "attached 1 picture", "attached %d pictures"},
            {:attach, "attached a file", "attached files"},
            {:loopyard, "called Loopyard once", "called Loopyard %d times"},
            {:tool, "used 1 tool", "used %d tools"}
          ],
          n = counts[sort],
          do: if(n == 1, do: one, else: String.replace(many, "%d", Integer.to_string(n)))

    case failures(failed) ++ words do
      [] ->
        "Thought"

      [<<first, tail::binary>> | rest] ->
        Enum.join([String.upcase(<<first>>) <> tail | rest], ", ")
    end
  end

  # Put the failure first so it remains visible on a narrow screen.
  defp failures([]), do: []

  defp failures(steps) do
    noun =
      case steps |> Enum.map(&sort(&1.tool)) |> Enum.uniq() do
        [:command] -> "command"
        [:edit] -> "edit"
        [:read] -> "file read"
        [:agent] -> "agent"
        [sort] when sort in [:loopyard, :attach] -> "Loopyard call"
        [:tool] -> "tool call"
        _ -> "step"
      end

    n = length(steps)
    ["#{n} #{noun}#{if n == 1, do: "", else: "s"} failed"]
  end

  defp sort("attached"), do: :attached
  defp sort("mcp__loopyard__attach_file"), do: :attach
  defp sort("mcp__loopyard__" <> _), do: :loopyard
  defp sort("Bash"), do: :command
  defp sort("Read"), do: :read
  defp sort(tool) when tool in ~w(Grep Glob WebSearch ToolSearch), do: :search
  defp sort(tool) when tool in ~w(Edit Write MultiEdit NotebookEdit), do: :edit
  defp sort(tool) when tool in ~w(Agent Task), do: :agent
  defp sort(_tool), do: :tool
end
