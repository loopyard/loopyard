defmodule Loopyard.HarnessCLIContractTest do
  @moduledoc """
  Run with mix test --only harness_cli after updating either CLI. Exercise
  real handshakes, the reader and the same controls presented to a person.
  No prompts, account credentials, project files or MCP servers are needed.
  """
  use ExUnit.Case, async: false
  alias Loopyard.Inference.{Capabilities, Commands, Controls, Reader, Session}
  alias LoopyardRunner.{OS, Tools}

  @moduletag :harness_cli
  @moduletag timeout: 90_000

  setup do
    home = Path.join(System.tmp_dir!(), "ly-contract-#{Loopyard.new_id()}")
    File.mkdir!(home)
    File.chmod!(home, 0o700)
    on_exit(fn -> File.rm_rf!(home) end)
    %{home: home}
  end

  test "Claude Code advertises its catalog and applies Plan and Default", %{home: home} do
    agent = %Loopyard.Agent{id: "fixture", folder: home}
    spec = Loopyard.Claude.start_spec(agent, "", home)

    args =
      [installed("claude") | spec.args] ++
        ["--strict-mcp-config", "--mcp-config", ~s({"mcpServers":{}})]

    env = [
      "CLAUDE_CONFIG_DIR=#{home}",
      "ANTHROPIC_API_KEY=sk-ant-test-dummy",
      "ANTHROPIC_BASE_URL=http://127.0.0.1:1",
      "DISABLE_AUTOUPDATER=1",
      "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1"
    ]

    with_cli(home, env, args, "claude", fn cli ->
      cli
      |> request(Session.initialize("claude"))
      |> check_catalog("/compact")
      |> switch("permission", "plan")
      |> switch("permission", "default")
    end)
  end

  test "codex-acp reports available commands, models and live collaboration changes", %{
    home: home
  } do
    args = [
      System.find_executable("elixir"),
      "--erl",
      "+S 2:2",
      "-pa",
      Application.app_dir(:loopyard_runner, "ebin"),
      "-e",
      "LoopyardRunner.Acp.main(System.argv())",
      "--",
      "--home",
      home,
      "--codex-account",
      "fixture",
      "--cwd",
      home,
      "--mode",
      "read-only",
      "--",
      installed("codex-acp")
    ]

    config = %{openai_base_url: "http://127.0.0.1:1/v1", analytics: %{enabled: false}}

    env = [
      "LOOPYARD_CODEX_AUTH=#{Loopyard.Codex.Credentials.auth_json("sk-proj-test-dummy")}",
      "OPENAI_BASE_URL=#{config.openai_base_url}",
      "CODEX_CONFIG=#{Jason.encode!(config)}"
    ]

    with_cli(home, env, args, "codex", fn cli ->
      cli
      |> await(fn r, _ -> r.capabilities["controls"] && r.capabilities["command_digest"] end)
      |> check_catalog("/status")
      |> switch("collaboration_mode", "plan")
      |> switch("collaboration_mode", "default")
    end)
  end

  defp installed(program) do
    Tools.find(program) || flunk("Install #{program} to check its CLI contract.")
  end

  defp with_cli(home, env, args, kind, check) do
    # A clean environment is important even when Loopyard runs these tests
    # inside a signed-in agent. Never inherit the caller's credentials.
    clean = [
      "-i",
      "HOME=#{home}",
      "USER=fixture",
      "LANG=en_US.UTF-8",
      "PATH=#{Tools.node_bin()}:#{System.get_env("PATH")}",
      "XDG_DATA_HOME=#{home}",
      "HTTP_PROXY=http://127.0.0.1:1",
      "HTTPS_PROXY=http://127.0.0.1:1"
    ]

    port =
      Port.open({:spawn_executable, System.find_executable("env")}, [
        :binary,
        :exit_status,
        line: 4_194_304,
        cd: home,
        args: clean ++ env ++ args
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)

    try do
      check.({port, %Reader{provider: kind}})
    after
      # Both clients write settings when they see EOF. Wait for the bridge
      # and client to finish before removing their disposable home.
      pids = [pid | OS.descendants(pid)]
      if Port.info(port), do: Port.close(port)
      Loopyard.Case.eventually(fn -> OS.alive(pids) == [] end, "#{kind} exited")
    end
  end

  defp check_catalog({_, r} = state, command) do
    assert Capabilities.models(r.capabilities) != []
    assert Commands.find(r.capabilities, command)
    state
  end

  defp switch({_, r} = state, key, value) do
    session =
      Session.compose(Session.integrations(r.provider), r.capabilities, nil, "fixture", false)

    assert {request, {:control, ^key, :ack}} =
             Controls.prepare(Map.put(session, :provider, r.provider), key, value)

    {port, changed} = request(state, request)
    controls = Session.integrations(r.provider).controls.choices(changed.capabilities, nil)
    assert Enum.any?(controls, &(&1.key == key and &1.value == value))
    {port, changed}
  end

  defp request({port, r} = state, {id, message}) do
    Port.command(port, [Session.encode(r.provider, message, "fixture"), "\n"])

    await(state, fn _, ops ->
      Enum.any?(ops, fn
        {:response, ^id, status, _} -> assert status == "success"
        _ -> false
      end)
    end)
  end

  defp await({port, r}, ready) do
    receive do
      {^port, {:data, {:eol, line}}} ->
        {:ok, m} = Session.decode(r.provider, line)
        {r, ops} = Reader.read(r, %{"k" => "out", "m" => m})
        if ready.(r, ops), do: {port, r}, else: await({port, r}, ready)

      {^port, {:data, {:noeol, _}}} ->
        flunk("#{r.provider} emitted a handshake line larger than 4 MiB")

      {^port, {:exit_status, code}} ->
        flunk("#{r.provider} exited during the handshake with status #{code}")
    after
      30_000 -> flunk("No response from #{r.provider} during the handshake")
    end
  end
end
