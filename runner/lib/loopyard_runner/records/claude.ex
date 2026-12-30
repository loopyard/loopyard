defmodule LoopyardRunner.Records.Claude do
  @moduledoc """
  Claude Code keeps `<its folder>/projects/<the working folder's full path,
  every character that is not a letter or a digit made a dash>/<session
  id>.jsonl`, with a folder of the same name beside it for what its
  sub-agents said.
  """
  @behaviour LoopyardRunner.Records
  alias LoopyardRunner.Roots

  @impl true
  def find(%{"session" => id, "cwd" => cwd}) when is_binary(cwd) do
    dir = Path.join([dir(), "projects", name(Roots.real(cwd))])

    {:ok, dir,
     for(
       name <- [id <> ".jsonl", id],
       File.exists?(Path.join(dir, name)),
       do: {name, Path.join(dir, name)}
     )}
  end

  def find(_unit), do: :error

  @doc "Claude Code's own folder on this machine: what a process started here uses."
  def dir,
    do:
      Application.get_env(:loopyard_runner, :claude_dir) ||
        Path.join(System.user_home() || "/", ".claude")

  @doc "The name it gives a working folder under `projects`."
  def name(cwd), do: String.replace(cwd, ~r/[^A-Za-z0-9]/, "-")
end
