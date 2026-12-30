defmodule LoopyardRunner.Records.Antigravity do
  @moduledoc """
  Antigravity (Gemini) keeps files and folders named by the session's id
  under the account's folder, and each of its sub-agents' the same way.
  """
  @behaviour LoopyardRunner.Records
  alias LoopyardRunner.Records

  @impl true
  def find(%{"session" => id, "account" => account}) when is_binary(account) do
    dir = Path.join([LoopyardRunner.state_dir(), "antigravity", account])

    {:ok, dir,
     for(
       id <- family(dir, [id], []),
       path <-
         Path.wildcard(
           Path.join(dir, "antigravity-cli/{conversations,brain,implicit,annotations}/#{id}*")
         ),
       do: {Path.relative_to(path, dir), path}
     )}
  end

  def find(_unit), do: :error

  # A conversation and the sub-agents it started, and theirs.
  defp family(_dir, [], seen), do: Enum.reverse(seen)

  defp family(dir, [id | rest], seen) do
    if id in seen do
      family(dir, rest, seen)
    else
      under = Path.join(dir, "antigravity-cli/brain/#{id}/.system_generated/subagents")

      started =
        with {:ok, names} <- File.ls(under) do
          for name <- names, id = Path.rootname(name), Records.id?(id), do: id
        else
          _ -> []
        end

      family(dir, rest ++ started, [id | seen])
    end
  end
end
