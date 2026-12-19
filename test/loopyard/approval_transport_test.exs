defmodule Loopyard.ApprovalTransportTest do
  use Loopyard.Case, async: false

  @moduledoc """
  Keep the real OS ownership check. This catches a broken stdio helper or
  bridge even if the in-VM proposal tests all pass.
  """
  @tag :tmp_dir
  test "a Codex approval survives a concurrent tool lookup", ctx do
    # Keep the path short enough for macOS's Unix socket limit.
    home = Path.join(System.tmp_dir!(), "lymcp-#{Loopyard.new_id()}")
    File.mkdir!(home)
    on_exit(fn -> File.rm_rf(home) end)
    start_supervised!({LoopyardRunner.Ports, path: LoopyardRunner.Ports.socket(home)})

    exe = System.find_executable("elixir")
    beam = ["--erl", "+S 2:2", "-pa", Application.app_dir(:loopyard_runner, "ebin")]
    mcp = beam ++ ["-e", "LoopyardRunner.MCP.main(System.argv())", "--", "--home", home]
    script = Path.expand("../support/fake_codex_mcp.exs", __DIR__)

    code = ~S"""
    [cli, script | flags] = System.argv()
    flags = Enum.take_while(flags, &(&1 != "--"))
    LoopyardRunner.Acp.main(flags ++ ["--", cli, "--erl", "+S 2:2", script])
    """

    acp = beam ++ ["-e", code, "--", exe, script, "--home", home]

    facts = %{
      "acp" => %{"command" => exe, "args" => acp},
      "mcp" => %{"command" => exe, "args" => mcp}
    }

    Machines.learned(ctx.machine.id, &Map.merge(&1, facts))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == facts["acp"] end)
    {:ok, codex} = Accounts.add_codex("Tools", "sk-proj-" <> String.duplicate("a", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    %{id: id} = agent(ctx, %{"account_id" => codex.id, "folder" => ctx.tmp_dir})
    :ok = Agents.send_message(id, "Run the check")

    eventually(fn -> said(id) != [] end, "the simultaneous lookup", 800)
    assert said(id) == ["Actions available."]
    eventually(fn -> Agents.summary(id).proposals != [] end)

    assert [%{ref: ref, generation: gen, title: "Synthetic receipt ✓"}] =
             Agents.summary(id).proposals

    assert :ok = Agents.decide(id, ref, false, nil, gen)
    eventually(fn -> phase(id) == :ready end)
    assert Enum.join(said(id)) == "Actions available.Receipt declined."
    assert Agents.summary(id).proposals == []
  end
end
