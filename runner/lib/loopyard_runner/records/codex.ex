defmodule LoopyardRunner.Records.Codex do
  @moduledoc """
  Codex keeps `<the account's Codex home>/sessions/<year>/<month>/<day>/
  rollout-<time>-<session id>.jsonl`.
  """
  @behaviour LoopyardRunner.Records

  @impl true
  def find(%{"session" => id, "account" => account}) when is_binary(account) do
    dir = Path.join([LoopyardRunner.state_dir(), "codex", account])

    {:ok, dir,
     for(
       path <- Path.wildcard(Path.join(dir, "sessions/**/*#{id}*")),
       File.regular?(path),
       do: {Path.relative_to(path, dir), path}
     )}
  end

  def find(_unit), do: :error
end
