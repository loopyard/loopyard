defmodule LoopyardRunner.ToolsTest do
  use ExUnit.Case, async: false

  alias LoopyardRunner.Tools

  setup do
    dir = Path.join(System.tmp_dir!(), "ly-tools-#{System.unique_integer([:positive])}")
    Application.put_env(:loopyard_runner, :tools_dir, dir)

    on_exit(fn ->
      Application.delete_env(:loopyard_runner, :tools_dir)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp codex(dir, version) do
    bin = Path.join([dir, "codex-acp", version, "node_modules", ".bin"])
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "codex-acp"), "#!/bin/sh\n")
    Path.join(bin, "codex-acp")
  end

  test "versions are kept side by side, newest first, and found by number", %{dir: dir} do
    old = codex(dir, "2.9.0")
    new = codex(dir, "2.16.0")
    # A half-done install is not a version.
    File.mkdir_p!(Path.join([dir, "codex-acp", "2.17.0.part"]))

    assert Tools.versions("codex-acp") == [{"2.16.0", new}, {"2.9.0", old}]
    assert Tools.find("codex-acp") == new
    assert Tools.find("codex-acp", "2.9.0") == old
    assert Tools.find("codex-acp", "1.0.0") == nil
    assert %{"codex-acp" => %{"2.16.0" => ^new, "2.9.0" => ^old}} = Tools.installed()
  end

  test "a version here is used as it is, not installed again", %{dir: dir} do
    path = codex(dir, "2.16.0")
    assert {:ok, ^path} = Tools.ensure("codex", "2.16.0", fn _ -> flunk("installed again") end)
  end

  test "Claude Code kept by Loopyard is found by its version", %{dir: dir} do
    claude = Path.join([dir, "claude", "2.1.340", "claude"])
    File.mkdir_p!(Path.dirname(claude))
    File.write!(claude, "#!/bin/sh\n")
    assert Tools.find("claude", "2.1.340") == claude
  end

  test "versions compare as versions, not as text" do
    assert Tools.compare("2.16.0", "2.9.0") == :gt
    assert Tools.compare("2.1.9", "2.1.10") == :lt
  end

  test "only Claude Code and Codex are installed" do
    assert {:error, _} = Tools.ensure("vim", nil, fn _ -> :ok end)
    assert {:error, _} = Tools.install("claude", "not-a-version", fn _ -> :ok end)
  end
end
