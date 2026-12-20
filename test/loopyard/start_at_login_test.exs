defmodule Loopyard.StartAtLoginTest do
  # Start at login over the machine link: the runner says how it stands in
  # its hello, an owner's change goes to it (`{:set_login, on}`) and what
  # launchd says then comes back (`{:login, report}`). launchd is the
  # stand-in (`LoopyardRunner.Login.Fake`); nothing here touches this Mac.
  # One runner link per VM, so not async.
  use Loopyard.Case, async: false

  alias LoopyardRunner.Login
  alias LoopyardRunner.Login.Fake

  setup do
    dir = Path.join(System.tmp_dir!(), "login-wire-#{System.unique_integer([:positive])}")
    Fake.stop()
    {:ok, _} = Fake.start(dir: dir)

    on_exit(fn ->
      Fake.stop()
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  defp login(id), do: Machines.facts(id)["login"]

  test "a runner says how it starts at login, and an owner's change comes back as launchd says it",
       ctx do
    # The runner of the case was started by hand, by its hello.
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    spec =
      Login.spec(
        "/Users/ana/.local/bin/loopyard",
        ["--url", "https://server:4040"],
        "/tmp/runner.log"
      )

    start_supervised!({LoopyardRunner.Link, Keyword.put(ctx.link, :login, spec)})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the machine attaching")

    assert %{"service" => "none", "self" => "hand", "installable" => true} = login(ctx.machine.id)

    Fake.set(calls: [])
    :ok = Machines.set_login(ctx.machine.id, true)

    eventually(
      fn -> login(ctx.machine.id)["service"] == "waiting" end,
      "the runner turning it on"
    )

    assert ["/bin/launchctl", "enable", "gui/501/ai.loopyard2.runner"] in Fake.calls()
    assert File.exists?(Path.join(ctx.dir, "ai.loopyard2.runner.plist"))

    :ok = Machines.set_login(ctx.machine.id, false)
    eventually(fn -> login(ctx.machine.id)["service"] == "off" end, "the runner turning it off")
    assert ["/bin/launchctl", "disable", "gui/501/ai.loopyard2.runner"] in Fake.calls()

    # The runner was never stopped to do it, and stays attached.
    for [_, verb | _] <- Fake.calls(), do: refute(verb in ["bootout", "bootstrap"])
    assert Machines.attached?(ctx.machine.id)
  end

  test "a runner from before this says nothing, and is sent nothing", ctx do
    {machine, _link} = joined("older-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    :ok = Machines.attach(machine.id, self(), %{"os" => "unix/darwin"}, [], :direct)
    assert Machines.set_login(machine.id, false) == :unavailable
    refute_receive {:send, {:set_login, _}}, 100

    # One that says it is asked.
    report = %{"service" => "on", "self" => "service"}
    :ok = Machines.attach(machine.id, self(), %{"login" => report}, [], :direct)
    assert Machines.set_login(machine.id, false) == :ok
    assert_receive {:send, {:set_login, false}}

    assert Machines.set_login(ctx.machine.id <> "-none", true) == :offline
  end

  test "the server takes a runner's login report in its shape, and nothing else" do
    peer = %{id: "m", hello: nil, assigns: %{machine: "m"}, version: 1, pid: self()}
    assert Loopyard.RunnerLink.handle_cast({:login, %{"service" => "on"}}, peer) == :ok
    assert Loopyard.RunnerLink.handle_cast({:login, %{"service" => <<0xC3>>}}, peer) == :dropped

    # Not a map: no clause takes it, and Tether drops it.
    assert_raise FunctionClauseError, fn ->
      apply(Loopyard.RunnerLink, :handle_cast, [{:login, "on"}, peer])
    end
  end

  test "this server's own machine is this server's launchd agent, named for its port" do
    port = Application.get_env(:loopyard, :port)
    label = "ai.loopyard.local-#{port}"

    Fake.set(
      env: %{"USER" => "ana", "XPC_SERVICE_NAME" => label},
      submitted: MapSet.new([label])
    )

    Machines.local()
    :ok = Machines.attach("local", self(), %{}, [], :local)
    eventually(fn -> is_map(login("local")) end, "the server saying it")
    assert %{"self" => "submitted", "manager" => ^label} = login("local")

    # A checkout (these tests) has no packed program to write in.
    Machines.set_login("local", true)
    eventually(fn -> is_binary(login("local")["error"]) end, "the refusal")
    assert login("local")["error"] =~ "development server"
    refute File.exists?(Path.join(Fake.get(:dir), label <> ".plist"))

    # Packed and kept by loopyard-live: the agent is written, not loaded.
    Application.put_env(
      :loopyard,
      :login_spec,
      Loopyard.CLI.login_spec("/Users/ana/.local/bin/loopyard", [lan: true], port)
    )

    on_exit(fn -> Application.delete_env(:loopyard, :login_spec) end)
    Machines.set_login("local", true)
    eventually(fn -> login("local")["service"] == "waiting" end, "the agent written")
    assert File.exists?(Path.join(Fake.get(:dir), label <> ".plist"))
    for [_, verb | _] <- Fake.calls(), do: refute(verb in ["bootout", "bootstrap", "remove"])
  end
end
