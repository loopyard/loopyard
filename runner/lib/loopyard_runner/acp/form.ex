defmodule LoopyardRunner.Acp.Form do
  @moduledoc "Translate ACP string forms into Loopyard questions without collecting secrets."

  def parse(%{"requestedSchema" => %{"type" => "object", "properties" => props} = schema} = p)
      when is_map(props) do
    keys = Enum.uniq(List.wrap(schema["required"]) ++ Map.keys(props))

    notes =
      for {key, %{"_meta" => %{"codex" => %{"role" => "user_note", "questionId" => q}}}} <- props,
          into: %{},
          do: {q, key}

    fields = for key <- keys, key not in Map.values(notes), do: field(key, props[key], notes[key])

    if Map.get(p, "mode", "form") == "form" and fields != [] and
         Enum.all?(props, fn {_, v} -> safe?(v) end) and Enum.all?(fields, &is_map/1) and
         length(Enum.uniq_by(fields, & &1.question)) == length(fields) do
      {Enum.map(fields, & &1.display), fields}
    else
      :unsupported
    end
  end

  def parse(_), do: :unsupported

  defp safe?(%{"type" => "string"} = v),
    do: v["format"] != "password" and get_in(v, ["_meta", "codex", "isSecret"]) != true

  defp safe?(_), do: false

  defp field(key, %{"title" => title} = prop, note) when is_binary(title) do
    choices = prop["oneOf"] || Enum.map(List.wrap(prop["enum"]), &%{"const" => &1})

    options =
      for %{"const" => value} = choice <- choices,
          is_binary(value),
          do: %{"label" => value, "description" => choice["description"] || ""}

    if length(options) == length(choices) do
      %{
        question: title,
        key: key,
        note: note,
        choices: Enum.map(options, & &1["label"]),
        display: %{
          "question" => title,
          "header" => prop["description"] || title,
          "options" => options
        }
      }
    end
  end

  defp field(_, _, _), do: nil

  def answer(
        %{"response" => %{"behavior" => "allow", "updatedInput" => %{"answers" => answers}}},
        fields
      )
      when is_map(answers) do
    content =
      Enum.reduce_while(fields, %{}, fn f, acc ->
        value = answers[f.question]

        cond do
          not is_binary(value) ->
            {:halt, nil}

          f.choices == [] or value in f.choices ->
            {:cont, Map.put(acc, f.key, value)}

          f.note && "None of the above" in f.choices ->
            {:cont, Map.merge(acc, %{f.key => "None of the above", f.note => value})}

          true ->
            {:halt, nil}
        end
      end)

    if content, do: %{"action" => "accept", "content" => content}, else: %{"action" => "cancel"}
  end

  def answer(_, _), do: %{"action" => "cancel"}
end
