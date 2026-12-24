defmodule LoopyardRunner.ToolsUpdateTest.Fake do
  @moduledoc false
  # A harness piece whose maker's newest release the test sets, and whose
  # installs it sees: nothing is fetched from anywhere.
  @behaviour LoopyardRunner.Tools.Installer

  defp dir, do: Path.join(Application.fetch_env!(:loopyard_runner, :tools_dir), "fakeagent")

  def title, do: "Fake agent"

  def versions do
    LoopyardRunner.Tools.newest_first(
      for v <- LoopyardRunner.Tools.ls(dir()),
          path = Path.join([dir(), v, "fakeagent"]),
          File.regular?(path),
          do: {v, path}
    )
  end

  def put(v) do
    path = Path.join([dir(), v, "fakeagent"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "#!/bin/sh\nexec cat\n")
    File.chmod!(path, 0o755)
    path
  end

  def latest, do: :persistent_term.get({__MODULE__, :latest})

  def refresh(_say) do
    send(:persistent_term.get({__MODULE__, :test}), :refreshed)
    :ok
  end

  def install(version, _say) do
    send(:persistent_term.get({__MODULE__, :test}), {:installed, version})
    {:ok, put(version)}
  end
end

defmodule LoopyardRunner.ToolsUpdateTest do
  # Loopyard keeps each harness piece up to date itself, once a day, and
  # passes over a version that did not start here.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Proc, Procs, Tools}
  alias LoopyardRunner.ToolsUpdateTest.Fake

  setup do
    dir = Path.join(System.tmp_dir!(), "ly-tools-update-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    Application.put_env(:loopyard_runner, :tools_dir, Path.join(dir, "tools"))

    Application.put_env(:loopyard_runner, :tools, [
      %{kind: "fake", program: "fakeagent", installer: Fake, prefer_path: false, fact: nil}
    ])

    :persistent_term.put({Fake, :test}, self())
    :persistent_term.put({Fake, :latest}, {:ok, "1.1.0"})

    on_exit(fn ->
      Application.delete_env(:loopyard_runner, :tools_dir)
      Application.delete_env(:loopyard_runner, :tools)
      :persistent_term.erase({Fake, :test})
      :persistent_term.erase({Fake, :latest})
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  test "find passes over a version marked bad here, until a newer one comes" do
    old = Fake.put("1.0.0")
    new = Fake.put("1.1.0")
    assert Tools.find("fakeagent") == new

    assert Tools.mark("fakeagent", "1.1.0", true) == :ok
    assert Tools.bad("fakeagent") == ["1.1.0"]
    assert Tools.find("fakeagent") == old
    assert Tools.current("fakeagent") == {"1.0.0", old}
    # Asked for by number, it is still there.
    assert Tools.find("fakeagent", "1.1.0") == new

    newer = Fake.put("1.2.0")
    assert Tools.find("fakeagent") == newer

    assert Tools.mark("fakeagent", "1.1.0", false) == :ok
    assert Tools.bad("fakeagent") == []
    assert Tools.mark("nothing-we-install", "1.0.0", true) == :error

    assert %{"versions" => %{"fakeagent" => %{"1.2.0" => ^newer}}, "bad" => %{"fakeagent" => []}} =
             Tools.report()
  end

  test "once a day, the newest release is fetched in the background, its runtime first" do
    Fake.put("1.0.0")
    test = self()
    assert Tools.roll_forward("fakeagent", fn -> send(test, :looked) end) == :started
    assert_receive :refreshed, 2_000
    assert_receive {:installed, "1.1.0"}, 2_000
    assert_receive :looked, 2_000
    assert is_integer(Tools.checked("fakeagent"))
    assert %{"checked" => %{"fakeagent" => _}} = Tools.report()

    # Not again the same day.
    assert Tools.roll_forward("fakeagent") == :fresh
    refute_receive :refreshed, 100
  end

  test "a release already here, or one that failed here, is not fetched again", %{dir: dir} do
    Fake.put("1.1.0")
    test = self()
    Tools.roll_forward("fakeagent", fn -> send(test, :looked) end)
    assert_receive :looked, 2_000
    refute_received {:installed, _}

    :persistent_term.put({Fake, :latest}, {:ok, "1.2.0"})
    Tools.mark("fakeagent", "1.2.0", true)
    File.rm!(Path.join([dir, "tools", "fakeagent", ".checked"]))
    Tools.roll_forward("fakeagent", fn -> send(test, :looked) end)
    assert_receive :looked, 2_000
    refute_received {:installed, _}
  end

  test "a machine left alone still looks daily, at each tool it has and no other" do
    test = self()
    # Nothing installed: nothing is looked at, nothing installed for it.
    Tools.roll_forward_all(fn name -> send(test, {:looked, name}) end)
    refute_receive {:looked, _}, 200
    refute_received {:installed, _}

    Fake.put("1.0.0")
    Tools.roll_forward_all(fn name -> send(test, {:looked, name}) end)
    assert_receive {:installed, "1.1.0"}, 2_000
    assert_receive {:looked, "fakeagent"}, 2_000

    # Not again the same day.
    Tools.roll_forward_all(fn name -> send(test, {:looked, name}) end)
    refute_receive {:looked, _}, 200
  end

  test "checking now always looks, and says what it found", %{dir: dir} do
    Fake.put("1.0.0")
    File.mkdir_p!(Path.join([dir, "tools", "fakeagent"]))
    File.touch!(Path.join([dir, "tools", "fakeagent", ".checked"]), {{2020, 1, 1}, {0, 0, 0}})
    test = self()
    say = fn line -> send(test, {:said, line}) end

    assert {:ok, _} = Tools.ensure("fake", nil, say)
    assert_receive {:installed, "1.1.0"}
    assert_receive {:said, "Updated to Fake agent 1.1.0. Agents use it from their next start."}
    assert System.os_time(:second) - Tools.checked("fakeagent") < 60

    # Checked again at once, even the same day: nothing newer.
    assert {:ok, _} = Tools.ensure("fake", nil, say)
    refute_received {:installed, _}
    assert_receive {:said, "Up to date: Fake agent 1.1.0 is the newest."}
  end

  test "the maker's server out of reach changes nothing" do
    Fake.put("1.0.0")
    :persistent_term.put({Fake, :latest}, {:error, "could not be reached"})
    test = self()
    Tools.roll_forward("fakeagent", fn -> send(test, :looked) end)
    assert_receive :looked, 2_000
    refute_received {:installed, _}
    assert Tools.versions("fakeagent") |> length() == 1
  end

  test "an agent starting rolls its harness forward; the next start runs the newest", %{dir: dir} do
    Fake.put("1.0.0")
    id = "u#{System.unique_integer([:positive])}"
    test = self()
    spec = %{cmd: "fakeagent", args: [], cwd: dir, env: %{}}
    opts = [sink: &send(test, &1), state_dir: Path.join(dir, "state")]

    assert {:started, ^id, _} = Procs.start(id, spec, opts)
    assert_receive {:installed, "1.1.0"}, 2_000
    assert_receive {:tools, %{"versions" => %{"fakeagent" => %{"1.1.0" => _}}}}, 2_000
    # The running one is untouched; the one started next is the newest.
    assert Tools.find("fakeagent") =~ "1.1.0"
    Proc.stop(id)
    assert_receive {:exited, ^id, _, _, tail}, 5_000
    assert tail =~ "Running fakeagent 1.0.0."
  end

  # --- led by the mothership: one version for every machine ---

  test "the version the mothership names is fetched exactly, and run when none is asked for" do
    Fake.put("1.0.0")
    newest = Fake.put("1.3.0")
    assert Tools.follow(%{"fakeagent" => "1.2.0", "node" => "v24.1.0"}) == :ok
    assert Tools.led?()
    assert Tools.named("fakeagent") == "1.2.0"

    assert Tools.catch_up() == :ok
    assert_received {:installed, "1.2.0"}
    # Not the newest here: the one named.
    assert Tools.find("fakeagent") =~ "1.2.0"
    assert Tools.find("fakeagent", "1.3.0") == newest
    assert %{"follows" => true, "failed" => %{}} = Tools.report()

    # Already here: not fetched again.
    Tools.catch_up()
    refute_received {:installed, _}
  end

  test "a tool this machine does not have is not fetched for it" do
    Tools.follow(%{"fakeagent" => "1.2.0"})
    Tools.catch_up()
    refute_received {:installed, _}
  end

  test "while led, the machine looks for no release by itself" do
    Fake.put("1.0.0")
    Tools.follow(%{"fakeagent" => "1.0.0"})
    test = self()
    assert Tools.roll_forward("fakeagent", fn -> send(test, :looked) end) == :fresh
    Tools.roll_forward_all(fn name -> send(test, {:looked, name}) end)
    refute_receive {:looked, _}, 200
    refute_received {:installed, _}
  end

  test "a mothership silent for three days leads no longer", %{dir: dir} do
    Fake.put("1.0.0")
    Tools.follow(%{"fakeagent" => "1.0.0"})
    file = Path.join([dir, "tools", ".fleet.json"])
    stale = %{JSON.decode!(File.read!(file)) | "at" => System.os_time(:second) - 3 * 86_400 - 1}
    File.write!(file, JSON.encode!(stale))
    refute Tools.led?()
    test = self()
    assert Tools.roll_forward("fakeagent", fn -> send(test, :looked) end) == :started
    assert_receive {:installed, "1.1.0"}, 2_000
    # The install has finished writing before the folder goes.
    assert_receive :looked, 2_000
  end

  test "a named version that cannot be fetched is said, and tried again next time" do
    defmodule Failing do
      def title, do: "Failing agent"
      def versions, do: [{"0.1.0", "/bin/cat"}]
      def install(v, _say), do: {:error, "Failing agent #{v} could not be fetched: no network."}
    end

    Application.put_env(:loopyard_runner, :tools, [
      %{kind: "failing", program: "failing", installer: Failing, prefer_path: false, fact: nil}
    ])

    Tools.follow(%{"failing" => "0.2.0"})
    Tools.catch_up()

    assert %{"failed" => %{"failing" => %{"version" => "0.2.0", "reason" => reason}}} =
             Tools.report()

    assert reason =~ "no network"
  end

  test "a named version says whether it runs: its version command, asked once it answered", %{
    dir: dir
  } do
    defmodule Answering do
      def title, do: "Answering agent"
      def root, do: Path.join(Application.fetch_env!(:loopyard_runner, :tools_dir), "answering")

      def versions do
        LoopyardRunner.Tools.newest_first(
          for v <- LoopyardRunner.Tools.ls(root()), do: {v, Path.join([root(), v, "answering"])}
        )
      end

      def install(v, _say), do: {:error, "Answering agent #{v} is not fetched in a test."}

      def runs?(path) do
        send(:persistent_term.get({LoopyardRunner.ToolsUpdateTest.Fake, :test}), {:asked, path})
        match?({:ok, {_, 0}}, LoopyardRunner.OS.Probe.run(path, ["--version"], 5_000))
      end
    end

    Application.put_env(:loopyard_runner, :tools, [
      %{
        kind: "answering",
        program: "answering",
        installer: Answering,
        prefer_path: false,
        fact: nil
      },
      %{kind: "fake", program: "fakeagent", installer: Fake, prefer_path: false, fact: nil}
    ])

    put = fn v, script ->
      path = Path.join([dir, "tools", "answering", v, "answering"])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, script)
      File.chmod!(path, 0o755)
      path
    end

    good = put.("1.0.0", "#!/bin/sh\necho 1.0.0\n")
    bad = put.("1.1.0", "#!/bin/sh\nexit 3\n")
    Fake.put("1.0.0")

    # Nothing named: nothing asked, and the tool that can be asked is
    # named all the same, so "not asked yet" is told from "never asked".
    assert Tools.runs() == %{"answering" => %{}}
    refute_received {:asked, _}

    Tools.follow(%{"answering" => "1.0.0", "fakeagent" => "1.0.0"})
    # Only a tool that can be asked says anything.
    assert %{"runs" => %{"answering" => %{"1.0.0" => true}}} = Tools.report()
    assert_received {:asked, ^good}
    # It answered: not asked again.
    assert Tools.runs() == %{"answering" => %{"1.0.0" => true}}
    refute_received {:asked, _}

    Tools.follow(%{"answering" => "1.1.0"})
    assert Tools.runs() == %{"answering" => %{"1.1.0" => false}}
    assert_received {:asked, ^bad}
    # Not asked again at once, and still said not to run.
    assert Tools.runs() == %{"answering" => %{"1.1.0" => false}}
    refute_received {:asked, _}

    # Named again by the mothership (Try again): asked afresh at once.
    Tools.follow(%{"answering" => "1.1.0"})
    assert Tools.runs() == %{"answering" => %{"1.1.0" => false}}
    assert_received {:asked, ^bad}

    # A version named that is not here says nothing.
    Tools.follow(%{"answering" => "2.0.0"})
    assert Tools.runs() == %{"answering" => %{}}
  end

  test "Codex says whether a version runs: codex-acp and the Codex beside it say their versions",
       %{dir: dir} do
    put = fn v, name, script ->
      path = Path.join([dir, "tools", "codex-acp", v, "node_modules", ".bin", name])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, script)
      File.chmod!(path, 0o755)
      path
    end

    says = "#!/bin/sh\n[ \"$1\" = --version ] && echo 1.0.0 && exit 0\nexit 9\n"
    good = put.("1.0.0", "codex-acp", says)
    put.("1.0.0", "codex", says)
    # The bridge is there and answers, but the Codex it carries does not
    # start on this machine (its program for another system, say).
    half = put.("1.1.0", "codex-acp", says)
    put.("1.1.0", "codex", "#!/bin/sh\nexit 126\n")
    # The bridge itself does not start.
    bad = put.("1.2.0", "codex-acp", "#!/bin/sh\nexit 1\n")
    # A package that carries no `codex` beside the bridge: the bridge's word.
    alone = put.("1.3.0", "codex-acp", says)

    assert Tools.Codex.runs?(good)
    refute Tools.Codex.runs?(half)
    refute Tools.Codex.runs?(bad)
    assert Tools.Codex.runs?(alone)

    # And it is in the report the mothership reads, as Claude Code's is.
    Application.delete_env(:loopyard_runner, :tools)
    Tools.follow(%{"codex-acp" => "1.0.0"})
    assert %{"runs" => %{"codex-acp" => %{"1.0.0" => true}}} = Tools.report()
    Tools.follow(%{"codex-acp" => "1.1.0"})
    assert %{"runs" => %{"codex-acp" => %{"1.1.0" => false}}} = Tools.report()
  end

  test "an agent installed first on a led machine gets the version named, not the newest", %{
    dir: dir
  } do
    Tools.follow(%{"fakeagent" => "1.0.5"})
    id = "u#{System.unique_integer([:positive])}"
    test = self()
    spec = %{cmd: "fakeagent", args: [], cwd: dir, env: %{}}
    opts = [sink: &send(test, &1), state_dir: Path.join(dir, "state")]

    assert {_, ^id, _} = Procs.start(id, spec, opts)
    assert_receive {:installed, "1.0.5"}, 2_000
    refute_received {:installed, "1.1.0"}
    Proc.stop(id)
  end
end
