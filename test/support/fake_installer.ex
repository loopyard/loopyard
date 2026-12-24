defmodule Loopyard.FakeInstaller do
  @moduledoc """
  A coding agent's installer for tests (`LoopyardRunner.Tools.Installer`):
  "installs" the stand-in for Claude (`test/support/fake_claude`) into the
  runner's tools folder as `fakeclaude` at the version asked for (1.0.0
  when none is), once the test says go (`:go`), or fails (`:fail`). It
  tells the test `{:installer, pid, version}` first. Never runs a
  real installer. `use/1` registers it as the runner's `claude` tool.
  """
  @behaviour LoopyardRunner.Tools.Installer

  @program "fakeclaude"
  @fake Path.expand("fake_claude", __DIR__)

  def program, do: @program

  @impl true
  def title, do: "Claude Code"

  @doc "Make this the runner's only tool, under a fresh tools folder, for `test`."
  def use(test) do
    dir = Path.join(System.tmp_dir!(), "ly-fake-tools-#{System.unique_integer([:positive])}")
    # Put back as it was: without it, the tools folder is the real one.
    was = Application.get_env(:loopyard_runner, :tools_dir)
    Application.put_env(:loopyard_runner, :tools_dir, dir)

    Application.put_env(:loopyard_runner, :tools, [
      %{kind: "claude", program: @program, installer: __MODULE__, prefer_path: false, fact: nil}
    ])

    :persistent_term.put({__MODULE__, :test}, test)

    fn ->
      if was,
        do: Application.put_env(:loopyard_runner, :tools_dir, was),
        else: Application.delete_env(:loopyard_runner, :tools_dir)

      Application.delete_env(:loopyard_runner, :tools)
      :persistent_term.erase({__MODULE__, :test})
      File.rm_rf!(dir)
    end
  end

  defp path(dir, version), do: Path.join([dir, @program, version, @program])
  defp dir, do: Application.fetch_env!(:loopyard_runner, :tools_dir)

  @impl true
  def versions do
    root = Path.join(dir(), @program)

    LoopyardRunner.Tools.newest_first(
      for v <- LoopyardRunner.Tools.ls(root),
          path = Path.join([root, v, @program]),
          File.regular?(path),
          do: {v, path}
    )
  end

  @impl true
  def install(version, say) do
    v = version || "1.0.0"
    say.("Fetching the stand-in for Claude Code.")
    send(:persistent_term.get({__MODULE__, :test}), {:installer, self(), v})

    receive do
      :go ->
        File.mkdir_p!(Path.dirname(path(dir(), v)))
        File.cp!(@fake, path(dir(), v))
        File.chmod!(path(dir(), v), 0o755)
        LoopyardRunner.Tools.done(say, "Claude Code #{v}", path(dir(), v))

      :fail ->
        {:error, "Claude Code #{v} could not be fetched: the stand-in said no."}
    end
  end

  @impl true
  def latest, do: {:ok, "1.0.0"}

  @impl true
  def runs?(path),
    do: match?({:ok, {_out, 0}}, LoopyardRunner.OS.Probe.run(path, ["--version"], 10_000))
end
