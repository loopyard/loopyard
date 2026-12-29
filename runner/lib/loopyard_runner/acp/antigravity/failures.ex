defmodule LoopyardRunner.Acp.Antigravity.Failures do
  @moduledoc """
  A turn that failed (a refused key, no quota) ends as one that went well,
  with the failure as its text.
  """
  @behaviour LoopyardRunner.Acp.Failures

  @impl true
  def said(%{"content" => %{"type" => "text", "text" => text}}) when is_binary(text) do
    case Regex.run(~r/\A\s*⚠ agent executor error:\s*(.+)/su, text) do
      [_, why] -> plain(why)
      _ -> nil
    end
  end

  def said(_), do: nil

  defp plain(why) do
    cond do
      why =~ "API_KEY_INVALID" ->
        "Google did not accept this account's API key."

      why =~ "RESOURCE_EXHAUSTED" ->
        "Google says this account is out of quota for now."

      true ->
        case Regex.run(~r/Message: (.+?), Status:/s, why) do
          [_, text] -> "Google answered: " <> String.slice(text, 0, 400)
          _ -> String.slice(String.trim(why), 0, 400)
        end
    end
  end
end
