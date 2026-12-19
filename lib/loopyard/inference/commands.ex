defmodule Loopyard.Inference.Commands do
  @moduledoc """
  Keep the native command catalog on the agent. The composer only receives
  a generation and a small page of matches. An empty update withdraws it.
  """
  @callback catalog(map()) :: :skip | [map()] | {:names, [map()]}
  @page_size 6

  def observe(nil, caps, _), do: caps

  def observe(module, caps, event) do
    case module.catalog(event) do
      :skip ->
        caps

      {:names, items} ->
        # A names-only update still withdraws removed entries. Preserve
        # descriptions for surviving commands from the richer handshake.
        previous = Map.new(caps["commands"] || [], &{&1.name, &1})
        catalog(caps, items, previous)

      items when is_list(items) ->
        catalog(caps, items, %{})
    end
  end

  defp catalog(caps, items, previous) do
    entries =
      items
      |> Enum.take(512)
      |> Enum.flat_map(&normalize/1)
      |> Enum.uniq_by(& &1.name)
      |> Enum.map(&Map.get(previous, &1.name, &1))

    digest =
      :crypto.hash(:sha256, :erlang.term_to_binary(entries)) |> Base.url_encode64(padding: false)

    Map.merge(caps, %{"commands" => entries, "command_digest" => digest})
  end

  defp normalize(%{"name" => name} = item) when is_binary(name) and byte_size(name) in 1..120 do
    if Regex.match?(~r/^\$?[\p{L}\p{N}][\p{L}\p{N}._:-]*\z/u, name) do
      token = if String.starts_with?(name, "$"), do: name, else: "/" <> name
      [%{name: token, hint: text(item["hint"], 100), description: text(item["description"], 180)}]
    else
      []
    end
  end

  defp normalize(_), do: []

  defp text(text, size) when is_binary(text),
    do: text |> String.slice(0, size) |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp text(_, _), do: ""

  def search(caps, query), do: page(caps, query, 0).matches

  def page(caps, <<prefix, term::binary>>, index)
      when prefix in [?/, ?$] and byte_size(term) <= 120 and is_integer(index) and index >= 0 do
    query = String.downcase(term)

    matches =
      (caps["commands"] || [])
      |> Enum.filter(fn %{name: <<marker, name::binary>>} ->
        (prefix == ?/ or marker == ?$) and String.contains?(String.downcase(name), query)
      end)
      |> Enum.sort_by(fn %{name: <<_, name::binary>>} ->
        not String.starts_with?(String.downcase(name), query)
      end)

    pages = div(length(matches) + @page_size - 1, @page_size)
    index = min(index, max(0, pages - 1))
    %{matches: Enum.slice(matches, index * @page_size, @page_size), page: index, pages: pages}
  end

  def page(_, _, _), do: %{matches: [], page: 0, pages: 0}

  @doc "A command is valid for one process, even if it exits before writing the line."
  def unconfirmed(reader) do
    for {_, {{:native, n}, _}} <- Enum.sort(reader.flying) do
      {:put,
       %{
         id: "command:#{n}",
         kind: :note,
         tone: :error,
         text: "Command delivery was unconfirmed. Check the agent before trying again.",
         at: reader.at,
         detail: nil
       }}
    end
  end

  def find(caps, name), do: Enum.find(caps["commands"] || [], &(&1.name == name))
end
