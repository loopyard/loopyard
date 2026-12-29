defmodule LoopyardRunner.Acp.Form do
  @moduledoc """
  ACP forms as Loopyard's questions, without collecting secrets: a line of
  text, one of several choices, or several of them. A choice is shown by its
  title and answered with its value.
  """

  @doc "The fields that hold a question's free text: `%{question key => note key}`."
  @callback notes(props :: map()) :: map()
  @callback secret?(prop :: map()) :: boolean()
  @doc "The answer when something else was typed beside what was picked, or nil."
  @callback other(field :: map(), picked :: [binary()], text :: binary()) :: map() | nil

  def parse(
        %{"requestedSchema" => %{"type" => "object", "properties" => props} = schema} = p,
        part
      )
      when is_map(props) do
    keys =
      Enum.uniq(
        List.wrap(schema["required"]) ++ Enum.sort_by(Map.keys(props), &{byte_size(&1), &1})
      )

    notes = part.notes(props)
    fields = for key <- keys, key not in Map.values(notes), do: field(key, props[key], notes[key])

    if Map.get(p, "mode", "form") == "form" and fields != [] and
         Enum.all?(props, fn {_, v} -> safe?(v, part) end) and Enum.all?(fields, &is_map/1) and
         length(Enum.uniq_by(fields, & &1.question)) == length(fields) do
      {Enum.map(fields, & &1.display), Enum.map(fields, &Map.delete(&1, :display))}
    else
      :unsupported
    end
  end

  def parse(_, _), do: :unsupported

  defp safe?(%{"type" => type} = v, part) when type in ["string", "array"],
    do: v["format"] != "password" and not part.secret?(v)

  defp safe?(_, _), do: false

  defp field(key, %{"title" => title} = prop, note) when is_binary(title) do
    many = prop["type"] == "array"
    choices = choices(prop)
    options = for %{"const" => value} = choice <- choices, is_binary(value), do: option(choice)
    labels = Enum.map(options, & &1["label"])

    # Two choices that read the same are told apart by their values.
    {options, labels} =
      if Enum.uniq(labels) == labels do
        {options, labels}
      else
        values = Enum.map(choices, & &1["const"])
        {Enum.zip_with(options, values, &Map.put(&1, "label", &2)), values}
      end

    if length(options) == length(choices) and (options != [] or not many) do
      %{
        question: title,
        key: key,
        note: note,
        many: many,
        labels: labels,
        values: Enum.map(choices, & &1["const"]),
        display:
          %{"question" => title, "header" => prop["description"], "options" => options}
          |> Map.reject(fn {_, v} -> is_nil(v) end)
          |> then(&if(many, do: Map.put(&1, "multiSelect", true), else: &1))
      }
    end
  end

  defp field(_, _, _), do: nil

  defp choices(%{"type" => "array", "items" => %{} = items}),
    do: items["anyOf"] || items["oneOf"] || Enum.map(List.wrap(items["enum"]), &%{"const" => &1})

  defp choices(prop),
    do: prop["oneOf"] || Enum.map(List.wrap(prop["enum"]), &%{"const" => &1})

  defp option(choice),
    do: %{
      "label" => choice["title"] || choice["const"],
      "description" => choice["description"] || ""
    }

  def answer(
        %{"response" => %{"behavior" => "allow", "updatedInput" => %{"answers" => answers}}},
        fields,
        part
      )
      when is_map(answers) do
    content =
      Enum.reduce_while(fields, %{}, fn f, acc ->
        case content(f, answers[f.question], part) do
          %{} = more -> {:cont, Map.merge(acc, more)}
          nil -> {:halt, nil}
        end
      end)

    if content, do: %{"action" => "accept", "content" => content}, else: %{"action" => "cancel"}
  end

  def answer(_, _, _), do: %{"action" => "cancel"}

  defp content(_, text, _) when not is_binary(text), do: nil
  defp content(%{labels: []} = f, text, _), do: %{f.key => text}

  defp content(f, text, part) do
    {picked, rest} = if f.many, do: several(text, f.labels), else: one(text, f.labels)
    values = for label <- picked, do: Enum.at(f.values, Enum.find_index(f.labels, &(&1 == label)))

    cond do
      rest == "" and values != [] -> %{f.key => if(f.many, do: values, else: hd(values))}
      rest != "" and f.note != nil -> part.other(f, values, rest)
      true -> nil
    end
  end

  defp one(text, labels), do: if(text in labels, do: {[text], ""}, else: {[], text})

  # What was ticked comes as the labels joined with ", ", then what was
  # typed. A label can have a comma in it, so they are taken off the front.
  defp several(text, labels) do
    label =
      labels
      |> Enum.sort_by(&(-String.length(&1)))
      |> Enum.find(&(text == &1 or String.starts_with?(text, &1 <> ", ")))

    if label do
      rest = text |> String.replace_prefix(label, "") |> String.replace_prefix(", ", "")
      {picked, rest} = several(rest, List.delete(labels, label))
      {[label | picked], rest}
    else
      {[], text}
    end
  end
end

defmodule LoopyardRunner.Acp.Form.Plain do
  @moduledoc "A form with nothing of the agent's own in it."
  @behaviour LoopyardRunner.Acp.Form
  def notes(_), do: %{}
  def secret?(_), do: false
  def other(_, _, _), do: nil
end
