defmodule LoopyardRunner.Acp.Permission do
  @moduledoc "Translate one ACP permission and the person's one-time decision."
  alias LoopyardRunner.Acp.{Harness, Tools}

  # Codex sends the tool and its arguments on the initial update. The
  # permission itself can be just an ID and a pending status.
  def request(t, call, meta) do
    {name, input, description} =
      with :pass <- Harness.first(t, :ask, [call, meta]) do
        {name, input} = Tools.shape(t, call)
        {name, input, call["title"]}
      end

    %{
      "subtype" => "can_use_tool",
      "tool_name" => name,
      "display_name" => name,
      "input" => input,
      "description" => description,
      "tool_use_id" => call["toolCallId"]
    }
  end

  # The page offers a decision about this call only. Never substitute a
  # session-wide or persistent choice, even when it is the only one offered.
  def can_ask?(options), do: not is_nil(option(options, "allow_once"))

  def outcome(response, options) do
    choice =
      case get_in(response, ["response", "behavior"]) do
        "allow" -> option(options, "allow_once")
        "deny" -> option(options, "reject_once")
        _ -> nil
      end

    case choice do
      nil -> %{"outcome" => "cancelled"}
      id -> %{"outcome" => "selected", "optionId" => id}
    end
  end

  defp option(options, kind) when is_list(options) do
    Enum.find_value(options, fn
      %{"kind" => ^kind, "optionId" => id} when is_binary(id) and id != "" ->
        if Enum.count(options, &match?(%{"optionId" => ^id}, &1)) == 1, do: id

      _ ->
        nil
    end)
  end

  defp option(_, _), do: nil
end
