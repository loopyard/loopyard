defmodule LoopyardRunner.Acp.Permission do
  @moduledoc "Map the response to one of the permission options offered by the requesting tool."
  def outcome(response, options) do
    behaviour = get_in(response, ["response", "behavior"])

    kinds =
      if behaviour == "allow",
        do: ["allow_once", "allow_always"],
        else: ["reject_once", "reject_always"]

    case Enum.find(kinds, fn k -> Enum.find(options, &(&1["kind"] == k)) end) do
      nil ->
        %{"outcome" => "cancelled"}

      kind ->
        %{
          "outcome" => "selected",
          "optionId" => Enum.find(options, &(&1["kind"] == kind))["optionId"]
        }
    end
  end
end
