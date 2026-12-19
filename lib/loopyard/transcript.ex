defmodule Loopyard.Transcript do
  @moduledoc """
  What a conversation shows: an ordered set of items, each with a stable id.

  It knows nothing about any harness. A reader (today `Loopyard.Inference.Reader`)
  turns a stream into `put` and `patch` operations on it. Because items keep
  their id and place when they change, a screen can update one in place.

  Kinds of item: `:user`, `:text`, `:thinking`, `:tool`, `:question`,
  `:permission`, `:plan`, `:note`.
  """
  defstruct items: %{}, next: 0

  @type item :: %{
          required(:id) => String.t(),
          required(:kind) => atom(),
          optional(atom()) => term()
        }

  def new, do: %__MODULE__{}

  @doc "Add an item, or replace the one with the same id where it already stands."
  def put(%__MODULE__{} = t, %{id: id} = item) do
    case t.items do
      %{^id => %{pos: pos}} -> %{t | items: Map.put(t.items, id, Map.put(item, :pos, pos))}
      _ -> %{t | items: Map.put(t.items, id, Map.put(item, :pos, t.next)), next: t.next + 1}
    end
  end

  @doc "Change fields of an item if it exists."
  def patch(%__MODULE__{} = t, id, fields) do
    case t.items do
      %{^id => item} -> %{t | items: Map.put(t.items, id, Map.merge(item, fields))}
      _ -> t
    end
  end

  @doc """
  Apply one operation from a reader: `{:put, item}`, `{:patch, id, fields}` or
  `{:merge, id, key, fields}` (merge into a map held in an item's field), or
  `{:move, id}` (the item goes to the end), or `{:rewind, id, note}` (the
  item and all after it go, the note in their place).
  Anything else is not about the transcript and leaves it as it is.
  """
  def change(%__MODULE__{} = t, {:put, item}), do: put(t, item)
  def change(%__MODULE__{} = t, {:patch, id, fields}), do: patch(t, id, fields)

  def change(%__MODULE__{} = t, {:merge, id, key, fields}) do
    case t.items do
      %{^id => item} -> patch(t, id, %{key => Map.merge(Map.get(item, key) || %{}, fields)})
      _ -> t
    end
  end

  # A message that waited takes its place when it is sent, not when it was typed.
  def change(%__MODULE__{} = t, {:move, id}) do
    case t.items do
      %{^id => item} ->
        %{t | items: Map.put(t.items, id, %{item | pos: t.next}), next: t.next + 1}

      _ ->
        t
    end
  end

  # A rewind: the item and everything after it go, and a note of how many
  # takes their place.
  def change(%__MODULE__{} = t, {:rewind, id, note}) do
    case t.items do
      %{^id => %{pos: pos}} ->
        {gone, kept} = Enum.split_with(t.items, fn {_id, item} -> item.pos >= pos end)
        steps = length(gone)

        text =
          "Rewound: your message and #{steps - 1} " <>
            if(steps - 1 == 1, do: "thing", else: "things") <>
            " after it were removed. Claude carries on from before it. " <>
            "Files it changed and commands it ran stay as they are."

        put(%{t | items: Map.new(kept)}, %{note | text: text})

      _ ->
        t
    end
  end

  def change(%__MODULE__{} = t, _other), do: t

  def get(%__MODULE__{items: items}, id), do: Map.get(items, id)

  @doc "The items in the order they first appeared."
  def list(%__MODULE__{items: items}), do: items |> Map.values() |> Enum.sort_by(& &1.pos)

  @doc "The item `id` and every item after it, in order; [] when there is no such item."
  def from(%__MODULE__{} = t, id) do
    case t.items do
      %{^id => %{pos: pos}} -> t |> list() |> Enum.filter(&(&1.pos >= pos))
      _ -> []
    end
  end

  @doc "The last visible items, even when a child generated hundreds of events."
  def conversation(%__MODULE__{items: items}, count) do
    items
    |> Map.values()
    |> Enum.filter(&Loopyard.Inference.Tasks.in_conversation?/1)
    |> Enum.sort_by(& &1.pos)
    |> Enum.take(-count)
  end

  @doc "The last `count` items."
  def tail(%__MODULE__{} = t, count), do: t |> list() |> Enum.take(-count)

  @doc """
  A plain-text account of the conversation, newest part kept, for handing to a
  new session when the old one cannot be resumed.
  """
  def record(%__MODULE__{} = t, max_chars \\ 24_000) do
    t
    |> list()
    |> Enum.flat_map(fn
      %{kind: :user, waiting: true} ->
        []

      %{kind: :user, native: true} ->
        []

      %{kind: :user, sender: %{"name" => name, "id" => id}, text: text} ->
        ["PEER AGENT #{inspect(name)} (#{id}): " <> clip(text, 2_000)]

      %{kind: :user, text: text} ->
        ["PERSON: " <> clip(text, 2_000)]

      %{kind: :text, text: text, parent: nil} ->
        ["ASSISTANT: " <> clip(text, 2_000)]

      %{kind: :plan, parent: nil, steps: [_ | _] = steps} ->
        summary = Enum.map_join(steps, "\n", fn {text, status} -> "[#{status}] " <> text end)
        ["ASSISTANT PLAN\n" <> clip(summary, 2_000)]

      %{kind: :tool, name: name, parent: nil} = tool ->
        ["[tool #{name}: #{tool.status}]"]

      _ ->
        []
    end)
    |> Enum.reverse()
    |> Enum.reduce_while({[], 0}, fn line, {acc, size} ->
      if size + byte_size(line) > max_chars,
        do: {:halt, {acc, size}},
        else: {:cont, {[line | acc], size + byte_size(line)}}
    end)
    |> elem(0)
    |> Enum.join("\n\n")
  end

  defp clip(text, max) when byte_size(text) > max, do: String.slice(text, 0, max) <> " …"
  defp clip(text, _max), do: text
end
