defmodule Loopyard.Format.PeopleAreTheirIds do
  @moduledoc """
  Format 1 to 2 (`Loopyard.Format`): what was kept under a person's NAME is
  kept under their id from now on. A person is the id they were given; the
  name is only a name, and after a rename another person may take it.

  Before this, three things were written by name:

    * `settings.json`: how each person lists agents, `agents_order:<name>`
      (lower case). Now `agents_order:<id>`. Where one person left several
      (under old names and the one they have now), the one under the name
      they have now wins. A key nobody can be found for is dropped: nothing
      could read it again.
    * `agents/<id>/log.jsonl`: who wrote a message and who decided
      something, `"by": name`. Now `"by": id`, and the name is looked up as
      it is shown (`LoopyardWeb.Chat.author/1`).
    * `probes/reports.jsonl`: who sent a report, `"by": name`, the same.

  A name is someone's when it is a person's name now, whatever its case and
  spacing; or, with only one person here, every name is theirs (there was
  nobody else to write it). A name nobody has now is left as it was: it is
  no one's id, so it shows as someone no longer here.

  Only lines with a `"by"` of their own are read and written again; every
  other line is kept byte for byte. Safe to run again: an id is left as is.
  """

  @doc "The files it rewrites."
  def touches, do: ["settings.json", "agents/*/log.jsonl", "probes/reports.jsonl"]

  @doc "Bring the home at `home` from keeping people by name to keeping them by id."
  def run(home) do
    case people(home) do
      [] ->
        :ok

      people ->
        settings(home, people)

        logs =
          Path.wildcard(Path.join([home, "agents", "*", "log.jsonl"])) ++
            Path.wildcard(Path.join([home, "probes", "reports.jsonl"]))

        Enum.each(logs, &rewrite(&1, people))
    end
  end

  defp people(home) do
    for file <- Path.wildcard(Path.join([home, "people", "*.json"])),
        {:ok, %{"id" => id, "name" => name}} when is_binary(id) <- [read_json(file)],
        do: {id, key(name || "")}
  end

  defp read_json(file) do
    with {:ok, text} <- File.read(file), do: Jason.decode(text)
  end

  # Two names are one when their letters are, whatever the case and spacing:
  # the old presence's rule, which is how they were written.
  defp key(name), do: name |> String.downcase() |> String.split() |> Enum.join(" ")

  # The id of whoever `by` stands for, or nil when nobody can be found.
  defp whose(by, people) do
    cond do
      List.keymember?(people, by, 0) -> by
      found = Enum.find(people, fn {_id, name} -> name == key(by) end) -> elem(found, 0)
      match?([_one], people) -> elem(hd(people), 0)
      true -> nil
    end
  end

  defp settings(home, people) do
    file = Path.join(home, "settings.json")

    with {:ok, %{} = map} <- read_json(file) do
      {orders, rest} =
        Enum.split_with(map, fn {key, _} -> String.starts_with?(key, "agents_order:") end)

      kept =
        orders
        |> Enum.map(fn {"agents_order:" <> by, value} -> {by, whose(by, people), value} end)
        |> Enum.reject(fn {_by, id, _value} -> is_nil(id) end)
        |> Enum.group_by(fn {_by, id, _value} -> id end)
        |> Map.new(fn {id, choices} ->
          now = choices |> Enum.find(fn {by, _, _} -> key(by) == own(people, id) end)
          {_by, _id, value} = now || hd(choices)
          {"agents_order:" <> id, value}
        end)

      if orders != [],
        do:
          Loopyard.write_private!(
            file,
            Jason.encode_to_iodata!(Map.merge(Map.new(rest), kept), pretty: true)
          )
    end

    :ok
  end

  defp own(people, id), do: people |> List.keyfind(id, 0) |> elem(1)

  # The file again, with each line's own "by" made an id; written beside it
  # and moved over it, and only when something changed.
  defp rewrite(file, people) do
    temp = file <> ".people-ids"

    # Raw and written in large pieces: an agent's log may be hundreds of
    # megabytes, and this runs before the server starts.
    changed =
      File.open!(temp, [:write, :binary, :raw, {:delayed_write, 1_048_576, 1_000}], fn out ->
        file
        |> File.stream!(:line, read_ahead: 1_048_576)
        |> Enum.reduce(false, fn line, changed ->
          case convert(line, people) do
            nil ->
              :ok = :file.write(out, line)
              changed

            new ->
              :ok = :file.write(out, new)
              true
          end
        end)
      end)

    if changed, do: File.rename!(temp, file), else: File.rm!(temp)
  end

  defp convert(line, people) do
    with true <- String.contains?(line, ~s("by":")),
         {:ok, %Jason.OrderedObject{values: values} = object} <-
           Jason.decode(line, objects: :ordered_objects),
         {"by", by} when is_binary(by) <- List.keyfind(values, "by", 0),
         id when is_binary(id) and id != by <- whose(by, people) do
      ending = if String.ends_with?(line, "\n"), do: "\n", else: ""
      values = List.keyreplace(values, "by", 0, {"by", id})
      Jason.encode!(%{object | values: values}) <> ending
    else
      _ -> nil
    end
  end
end
