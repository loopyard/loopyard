defmodule Loopyard.MoveRealCliTest do
  @moduledoc """
  The real Claude Code CLI carries on its own session in a folder that was
  moved with a pack (`LoopyardRunner.Pack`): the proof that a moved agent
  resumes, and is not started over.

      mix test --only claude_cli test/loopyard/move_real_cli_test.exs

  No account is used and nothing of the person's is read or written: each
  "machine" is a scratch HOME under the system's temporary folder, and the
  CLI talks to a stand-in for the Messages API on this machine
  (`test/support/fake_messages_api.py`), which answers with how many
  messages it was sent and what the person's turns said. A resumed session
  sends its earlier turns again; a new one does not.
  """
  use ExUnit.Case, async: false

  alias LoopyardRunner.Pack
  alias LoopyardRunner.Pack.Driver.Posix

  @moduletag timeout: 300_000

  # The version this was last checked with.
  @checked "2.1.356"
  @port 5811

  # Codex: `codex-cli 0.153.2`.
  @codex_checked "0.153.2"

  setup ctx do
    name = if ctx[:codex_cli], do: "codex", else: "claude"
    claude = System.find_executable(name) || flunk("the #{name} CLI is not installed")
    {version, 0} = System.cmd(claude, ["--version"], stderr_to_stdout: true)
    checked = if ctx[:codex_cli], do: @codex_checked, else: @checked

    if not String.contains?(version, checked),
      do: IO.puts("#{name} #{String.trim(version)}; last checked with #{checked}")

    tmp =
      LoopyardRunner.Roots.real(
        Path.join(System.tmp_dir!(), "ly-real-cli-#{System.unique_integer([:positive])}")
      )

    File.mkdir_p!(tmp)
    log = Path.join(tmp, "api.jsonl")
    stub = Path.expand("../support/fake_messages_api.py", __DIR__)

    api =
      Port.open({:spawn_executable, System.find_executable("python3")}, [
        :binary,
        args: [stub, "#{@port}", log]
      ])

    {:os_pid, pid} = Port.info(api, :os_pid)
    Process.sleep(700)
    was = Application.get_env(:loopyard_runner, :claude_dir)
    state_was = Application.get_env(:loopyard_runner, :state_dir)

    on_exit(fn ->
      System.cmd("kill", ["#{pid}"], stderr_to_stdout: true)

      if was,
        do: Application.put_env(:loopyard_runner, :claude_dir, was),
        else: Application.delete_env(:loopyard_runner, :claude_dir)

      if state_was,
        do: Application.put_env(:loopyard_runner, :state_dir, state_was),
        else: Application.delete_env(:loopyard_runner, :state_dir)

      File.rm_rf(tmp)
    end)

    {:ok, claude: claude, tmp: tmp, log: log}
  end

  # One turn of the real CLI in `folder`, as the machine whose home is `home`.
  defp turn(ctx, home, folder, text, resume \\ nil) do
    File.mkdir_p!(home)

    env = [
      {"HOME", home},
      {"ANTHROPIC_BASE_URL", "http://127.0.0.1:#{@port}"},
      {"ANTHROPIC_API_KEY", "sk-ant-stub-not-a-key"},
      {"ANTHROPIC_AUTH_TOKEN", nil},
      {"CLAUDE_CONFIG_DIR", nil},
      {"CLAUDE_CODE_OAUTH_TOKEN", nil},
      {"DISABLE_TELEMETRY", "1"},
      {"DISABLE_AUTOUPDATER", "1"},
      {"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1"}
    ]

    args =
      ["-p", text, "--output-format", "json"] ++ if(resume, do: ["--resume", resume], else: [])

    line =
      Enum.map_join([ctx.claude | args], " ", &("'" <> String.replace(&1, "'", "'\\''") <> "'"))

    {out, _} =
      System.cmd("/bin/sh", ["-c", line <> " < /dev/null 2>/dev/null"], cd: folder, env: env)

    # A session it does not find is refused with nothing on its output.
    case out |> String.split("\n", trim: true) |> List.last() do
      nil -> %{"is_error" => true, "said" => nil}
      line -> Jason.decode!(line)
    end
  end

  # What the stand-in API was last sent: how many messages, and the person's turns.
  defp last_request(ctx) do
    ctx.log |> File.read!() |> String.split("\n", trim: true) |> List.last() |> Jason.decode!()
  end

  # What a machine that has nothing of a folder answers to its list.
  defp nothing, do: {:ok, ~s({"have":[],"parts":[]}\n)}

  # Received and put in place, as a move of that one part.
  defp put(place, input) do
    got = Pack.unpack(Posix, place, input, fn _ -> :ok end, move: "cli", part: "cli-1")
    assert %{"ok" => true} = got
    part = got |> Map.take(~w(files bytes sha)) |> Map.put("id", "cli-1")
    assert %{"ok" => true} = Pack.ask("place", %{"move" => "cli", "units" => [part]})
    assert %{"ok" => true} = Pack.ask("settle", %{"move" => "cli"})
    got
  end

  # A unit packed as machine `from_home` and unpacked as machine `to_home`.
  defp carry(from_home, from, to_home, to) do
    Application.put_env(:loopyard_runner, :claude_dir, Path.join(from_home, ".claude"))
    Application.put_env(:loopyard_runner, :state_dir, Path.join(from_home, "runner"))
    {:ok, sources} = Pack.sources(from)
    {:ok, chunks} = Agent.start_link(fn -> [] end)

    {:ok, sent} =
      Pack.pack(Posix, sources, &Agent.update(chunks, fn had -> [&1 | had] end), &nothing/0)

    {:ok, rest} = Agent.start_link(fn -> chunks |> Agent.get(& &1) |> Enum.reverse() end)

    input = fn ->
      Agent.get_and_update(rest, fn
        [] -> {:eof, []}
        [chunk | more] -> {{:ok, chunk}, more}
      end)
    end

    Application.put_env(:loopyard_runner, :claude_dir, Path.join(to_home, ".claude"))
    Application.put_env(:loopyard_runner, :state_dir, Path.join(to_home, "runner"))
    {:ok, place} = Pack.place(to)
    got = put(place, input)
    assert got["files"] == sent.files and got["bytes"] == sent.bytes
    got
  end

  defp session(id, cwd, was \\ nil) do
    unit = %{
      "kind" => "session",
      "harness" => "claude",
      "session" => id,
      "cwd" => cwd,
      "account" => "a"
    }

    if was, do: Map.put(unit, "was", was), else: unit
  end

  @tag :claude_cli
  test "a session started in one folder is carried on in the moved folder, at another path",
       ctx do
    one = Path.join(ctx.tmp, "one")
    two = Path.join(ctx.tmp, "two")
    from = Path.join(one, "work/shop")
    to = Path.join(two, "projects/elsewhere/shop-moved")
    File.mkdir_p!(from)
    File.write!(Path.join(from, "notes.txt"), "the folder's own file\n")

    first = turn(ctx, one, from, "remember the word marigold")
    assert first["is_error"] == false
    id = first["session_id"]
    assert last_request(ctx)["users"] |> List.last() =~ "marigold"

    # Moved: the folder, then the session's record, as a move carries them.
    carry(one, %{"kind" => "folder", "path" => from}, two, %{"kind" => "folder", "path" => to})
    carry(one, session(id, from), two, session(id, to, from))
    assert File.read!(Path.join(to, "notes.txt")) == "the folder's own file\n"

    second = turn(ctx, two, to, "what was the word", id)
    assert second["is_error"] == false
    # The same session, and its earlier turn was sent again with the new one.
    assert second["session_id"] == id
    request = last_request(ctx)
    assert Enum.any?(request["users"], &(&1 =~ "marigold"))
    assert List.last(request["users"]) =~ "what was the word"
    assert request["n"] >= 3

    # Without its record there, the same CLI does not find the session:
    # so it was the record that carried it, not something else.
    three = Path.join(ctx.tmp, "three")
    bare = Path.join(three, "shop")
    File.mkdir_p!(bare)
    lost = turn(ctx, three, bare, "what was the word", id)
    assert lost["is_error"] == true or lost["session_id"] != id
  end

  @tag :claude_cli
  test "the same path on the new machine: carried on there too", ctx do
    one = Path.join(ctx.tmp, "one")
    two = Path.join(ctx.tmp, "two")
    path = Path.join(ctx.tmp, "same/work/shop")
    File.mkdir_p!(path)
    File.write!(Path.join(path, "notes.txt"), "here\n")

    first = turn(ctx, one, path, "remember the word heliotrope")
    id = first["session_id"]

    # One disk stands in for two machines, so the folder is packed, taken
    # away, and unpacked at the very same path as the other machine.
    Application.put_env(:loopyard_runner, :claude_dir, Path.join(one, ".claude"))
    {:ok, sources} = Pack.sources(%{"kind" => "folder", "path" => path})
    {:ok, chunks} = Agent.start_link(fn -> [] end)

    {:ok, _} =
      Pack.pack(Posix, sources, &Agent.update(chunks, fn had -> [&1 | had] end), &nothing/0)

    File.rename!(path, path <> "-on-the-old-machine")
    {:ok, rest} = Agent.start_link(fn -> chunks |> Agent.get(& &1) |> Enum.reverse() end)

    input = fn ->
      Agent.get_and_update(rest, fn
        [] -> {:eof, []}
        [chunk | more] -> {{:ok, chunk}, more}
      end)
    end

    {:ok, place} = Pack.place(%{"kind" => "folder", "path" => path})
    put(place, input)
    carry(one, session(id, path), two, session(id, path, path))

    second = turn(ctx, two, path, "what was the word", id)
    assert second["is_error"] == false
    assert second["session_id"] == id
    assert Enum.any?(last_request(ctx)["users"], &(&1 =~ "heliotrope"))
  end

  # One turn of the real Codex CLI in `folder`, as the machine whose home
  # is `home`, with the account's Codex home where a runner keeps it.
  defp codex_turn(ctx, home, folder, text, resume \\ nil) do
    codex_home = Path.join([home, "runner", "codex", "acct1"])
    File.mkdir_p!(codex_home)

    env = [
      {"HOME", home},
      {"CODEX_HOME", codex_home},
      {"STUB_KEY", "stub-not-a-key"},
      {"OPENAI_API_KEY", nil}
    ]

    provider =
      ~s|model_providers.stub={name="stub", base_url="http://127.0.0.1:#{@port}/v1", wire_api="responses", env_key="STUB_KEY"}|

    args =
      ["exec"] ++
        if(resume, do: ["resume", resume], else: []) ++
        [
          "--skip-git-repo-check",
          "-c",
          "model_provider=stub",
          "-c",
          provider,
          "-c",
          "model=stub-model",
          text
        ]

    line =
      Enum.map_join([ctx.claude | args], " ", &("'" <> String.replace(&1, "'", "'\\''") <> "'"))

    {out, _} = System.cmd("/bin/sh", ["-c", line <> " < /dev/null 2>&1"], cd: folder, env: env)
    out
  end

  defp codex_session(id),
    do: %{"kind" => "session", "harness" => "codex", "session" => id, "account" => "acct1"}

  @tag :codex_cli
  test "Codex: a session started in one folder is carried on in the moved folder, at another path",
       ctx do
    one = Path.join(ctx.tmp, "one")
    two = Path.join(ctx.tmp, "two")
    from = Path.join(one, "work/shop")
    to = Path.join(two, "projects/elsewhere/shop-moved")
    File.mkdir_p!(from)
    File.write!(Path.join(from, "notes.txt"), "the folder's own file\n")

    out = codex_turn(ctx, one, from, "remember the word marigold")
    assert [_, id] = Regex.run(~r/session id: ([0-9a-f-]{36})/, out)
    assert last_request(ctx)["users"] |> List.last() =~ "marigold"
    turns = length(last_request(ctx)["users"])

    carry(one, %{"kind" => "folder", "path" => from}, two, %{"kind" => "folder", "path" => to})
    got = carry(one, codex_session(id), two, codex_session(id))
    assert got["files"] == 1

    out = codex_turn(ctx, two, to, "what was the word", id)
    # The same session, and its earlier turn was sent again with the new one.
    assert out =~ "session id: #{id}"
    request = last_request(ctx)
    assert Enum.any?(request["users"], &(&1 =~ "marigold"))
    assert List.last(request["users"]) =~ "what was the word"
    assert length(request["users"]) > turns

    # Without its record there, the same CLI does not find the session.
    three = Path.join(ctx.tmp, "three")
    bare = Path.join(three, "shop")
    File.mkdir_p!(bare)
    lost = codex_turn(ctx, three, bare, "what was the word", id)
    refute lost =~ "session id: #{id}"
  end
end
