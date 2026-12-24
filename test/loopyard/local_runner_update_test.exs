defmodule Loopyard.LocalRunnerUpdateTest do
  # The runner on the server's own machine taking the server's build after
  # a deploy: told `{:restart, build, how}` over the socket file, it stops
  # once every process is held by a keeper and none waits on an answer, and
  # says what it waits for meanwhile. Stopping is a message to the test
  # (`restart:`): nothing here stops this VM. One runner link per VM, so not
  # async.
  use Loopyard.Case, async: false

  alias Loopyard.RunnerLink
  alias LoopyardRunner.{Ports, Proc, Procs}

  setup ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the plain runner going")
    unless RunnerLink.listening?(), do: start_supervised!(RunnerLink)
    :ok
  end

  defp local_runner do
    test = self()

    start_supervised!(
      {LoopyardRunner.Link,
       [
         url: "http://127.0.0.1",
         token: File.read!(Machines.local_token_file()),
         machine: Machines.local().name,
         socket: RunnerLink.path(),
         build: "run-A",
         restart: fn -> send(test, :restarted) end,
         name: :local_upgrading
       ]},
      id: :local_upgrading
    )

    eventually(fn -> Machines.attached?("local") end, "the local runner attaching")
    assert Machines.facts("local")["restarts"] == true
    assert Machines.facts("local")["build"] == "run-A"
  end

  defp update, do: Machines.facts("local")["update"]

  # A process as a system with no keeper starts it: a port, which a stop
  # would end.
  defp unkept do
    id = "install-local-hold-#{System.unique_integer([:positive])}"
    Application.put_env(:loopyard_runner, :system, LoopyardRunner.Systems.None)

    Procs.start(id, %{cmd: "/bin/sleep", args: ["120"], cwd: System.tmp_dir!(), env: %{}},
      sink: fn _ -> :ok end
    )

    Application.delete_env(:loopyard_runner, :system)
    refute Proc.kept?(id)
    on_exit(fn -> Proc.stop(id) end)
    id
  end

  test "a build that changed only the server is not another one to it" do
    was = Application.get_env(:loopyard, :build)
    on_exit(fn -> Application.put_env(:loopyard, :build, was) end)
    Application.put_env(:loopyard, :build, "srv-B")
    bundle = Path.join(System.tmp_dir!(), "same-#{System.unique_integer([:positive])}.bundle")
    on_exit(fn -> File.rm(bundle) end)
    before = Application.get_env(:loopyard, :bundle)

    on_exit(fn ->
      if before,
        do: Application.put_env(:loopyard, :bundle, before),
        else: Application.delete_env(:loopyard, :bundle)
    end)

    Application.put_env(:loopyard, :bundle, bundle)
    lib = &to_string(:code.lib_dir(&1))
    %{hash: hash} = Loopyard.Bundle.cut(lib, bundle, name: "t", erts: "17")

    kernel = Map.put(LoopyardKernel.about(), "bundle", hash)
    facts = %{"build" => "run-A", "kernel" => kernel}
    refute Loopyard.LocalRunner.outdated?(facts)
    assert Loopyard.LocalRunner.outdated?(put_in(facts["kernel"]["bundle"], "another"))
    assert Loopyard.LocalRunner.outdated?(put_in(facts["kernel"]["erts"], "1"))
    assert Loopyard.LocalRunner.outdated?(put_in(facts["kernel"]["build"], "another"))
    assert Loopyard.LocalRunner.outdated?(%{"build" => "run-A"})
  end

  test "with every process held, it stops at once for the server's build" do
    local_runner()
    Machines.send_to("local", {:restart, "srv-B", :idle})
    assert_receive :restarted, 10_000
    eventually(fn -> match?(%{"state" => "switching", "build" => "srv-B"}, update()) end)
  end

  test "its own build again changes nothing" do
    local_runner()
    Machines.send_to("local", {:restart, "run-A", :idle})
    refute_receive :restarted, 1_500
  end

  test "a process no keeper holds is waited for, and said; it stops once it ends, or at once when asked" do
    hold = unkept()
    local_runner()
    Machines.send_to("local", {:restart, "srv-B", :idle})

    eventually(
      fn -> match?(%{"state" => "waiting", "agents" => 1, "asking" => 0}, update()) end,
      "the machine waiting",
      2_400
    )

    words = LoopyardWeb.SoftwareLine.words(nil, update(), nil, "Loopyard", "Studio")
    assert words.line == "Update ready, waiting for 1 agent"
    assert words.action == {"now", "Update"}

    refute_received :restarted
    Proc.stop(hold)
    assert_receive :restarted, 30_000
  end

  test "Update now stops at once, whatever it waits for" do
    unkept()
    local_runner()
    Machines.send_to("local", {:restart, "srv-B", :idle})
    eventually(fn -> match?(%{"state" => "waiting"}, update()) end, "the machine waiting", 2_400)
    Machines.send_to("local", {:restart, "srv-B", :now})
    assert_receive :restarted, 10_000
  end

  test "an answer waited for is said as what it waits for; an ask whose asker is gone holds nothing" do
    id = "install-local-asker-#{System.unique_integer([:positive])}"

    Procs.start(id, %{cmd: "/bin/sleep", args: ["120"], cwd: System.tmp_dir!(), env: %{}},
      sink: fn _ -> :ok end
    )

    on_exit(fn -> Proc.stop(id) end)
    eventually(fn -> Proc.os_pid(id) != nil end, "the process running")
    assert Proc.kept?(id)

    unless Process.whereis(Ports), do: start_supervised!(Ports)
    test = self()

    asker =
      spawn(fn ->
        send(test, {:answered, Ports.propose(id, %{"kind" => "confirm", "text" => "May I?"})})
      end)

    refute_receive {:answered, _}, 500
    eventually(fn -> length(Ports.proposals()) == 1 end, "the ask held")
    assert Procs.waits_for() == 1

    words =
      LoopyardWeb.SoftwareLine.words(
        nil,
        %{"state" => "waiting", "build" => "srv-B", "agents" => 0, "asking" => 1},
        nil,
        "Loopyard",
        "Studio"
      )

    assert words.line == "Update ready, waiting for an answer to a request on Studio"

    # The tools' connection that asked went away: the ask goes with it.
    Process.exit(asker, :kill)
    eventually(fn -> Ports.proposals() == [] end, "the stale ask dropped")
    assert Procs.waits_for() == 0
  end

  test "the server's build against its runner's" do
    Application.put_env(:loopyard, :build, "srv-B")
    on_exit(fn -> Application.delete_env(:loopyard, :build) end)
    assert Loopyard.LocalRunner.outdated?(%{"build" => "run-A"})
    refute Loopyard.LocalRunner.outdated?(%{"build" => "srv-B"})
    # From a checkout, or a runner that says no build: never.
    refute Loopyard.LocalRunner.outdated?(%{})
  end
end
