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
end
