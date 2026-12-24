defmodule Loopyard.TerminalsTest do
  # A shell on a machine for an owner, end to end: the test machine's real
  # runner linked over TLS from inside this VM, a real login shell on a
  # real pty there (`loopyard-pty`), and the server's gate
  # (`Loopyard.Terminals`). Not async: one runner link per VM.
  use Loopyard.Case, async: false

  import ExUnit.CaptureLog

  alias Loopyard.{People, RecordingProxy, Terminals, TestSession}
  alias Loopyard.Terminals.Local

  @size %{rows: 24, cols: 80}

  setup do
    on_exit(fn -> Application.delete_env(:loopyard_runner, :refused) end)
    :ok
  end

  defp owner_viewer do
    {person, device, _secret} = TestSession.device("Terminal owner", "owner")
    {{:person, person.id, device.id}, person, device}
  end

  defp member_viewer do
    {person, device, _secret} = TestSession.device("Terminal member", "member")
    {:person, person.id, device.id}
  end

  defp type(id, line), do: Terminals.input(id, line <> "\r")

  # What terminal `id` shows until `pattern` is in it (taken as shown).
  defp until(id, pattern, acc \\ "") do
    if acc =~ pattern do
      acc
    else
      receive do
        {:terminal, ^id, {:out, bytes}} ->
          Terminals.taken(id, byte_size(bytes))
          # Every byte had of it, as its page counts them.
          Process.put({:had, id}, Process.get({:had, id}, 0) + byte_size(bytes))
          until(id, pattern, acc <> bytes)

        {:terminal, ^id, other} ->
          flunk("ended (#{inspect(other)}) before #{inspect(pattern)}: #{inspect(acc)}")
      after
        20_000 -> flunk("no #{inspect(pattern)} in #{inspect(acc)}")
      end
    end
  end

  defp ended(id) do
    receive do
      {:terminal, ^id, {:out, bytes}} ->
        Terminals.taken(id, byte_size(bytes))
        ended(id)

      {:terminal, ^id, {:ended, reason}} ->
        reason

      {:terminal, ^id, {:exited, status}} ->
        {:exited, status}
    after
      15_000 -> flunk("terminal #{id} never ended")
    end
  end

  defp shell_pid(id) do
    type(id, "echo SHELL:${$}:")
    [_, pid] = Regex.run(~r/SHELL:(\d+):/, until(id, ~r/SHELL:\d+:/))
    pid
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

  test "an owner gets a working shell, typed into and read back", ctx do
    {viewer, _, _} = owner_viewer()
    assert {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    type(id, "echo READ-$((20+3)); test -t 0 && echo IS-A-TTY | tr A-Z a-z")
    out = until(id, ~r/is-a-tty/)
    assert out =~ "READ-23"

    Terminals.resize(id, 40, 120)
    Process.sleep(200)
    type(id, "stty size")
    until(id, ~r/40 120/)

    type(id, "exit 3")
    assert ended(id) == {:exited, 3}
    eventually(fn -> Terminals.count(ctx.machine.id) == 0 end)
  end

  test "the link dropping (a runner switch) leaves the shell: it is taken up again, nothing lost or twice",
       ctx do
    {viewer, _, _} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    pid = shell_pid(id)

    type(id, "for i in $(seq 1 40); do echo N$i; sleep 0.05; done; echo DONE-$((40+2))")
    before = until(id, ~r/N3\r?\n/)

    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    # Typed while the link is down: kept, and typed once it is back.
    type(id, "echo AFTER-$((5+5))")
    Process.sleep(2_500)
    start_supervised!({LoopyardRunner.Link, ctx.link})

    out = before <> until(id, ~r/AFTER-10/)
    assert out =~ "DONE-42"
    # Every line once, in order: nothing lost or shown twice across the drop.
    numbers = Regex.scan(~r/^N(\d+)\r?$/m, out, capture: :all_but_first) |> List.flatten()
    assert numbers == Enum.map(1..40, &Integer.to_string/1)
    assert shell_pid(id) == pid

    Terminals.close(id)
    eventually(fn -> Terminals.count(ctx.machine.id) == 0 end)
    eventually(fn -> not alive?(pid) end, "the shell ending with its terminal")
  end

  # As this server stopping does it: the link goes first, then the
  # terminal's process is shut down with the rest, telling nobody.
  defp server_gone(ctx, id) do
    [{session, _}] = Registry.lookup(Loopyard.Terminals.Registry, id)
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    :ok = DynamicSupervisor.terminate_child(Loopyard.Terminals.Supervisor, session)
    assert Terminals.count(ctx.machine.id) == 0
  end

  test "this server restarting leaves the shell: its page takes it up again from the byte it had",
       ctx do
    {viewer, _, _} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    pid = shell_pid(id)

    type(id, "for i in $(seq 1 40); do echo N$i; sleep 0.05; done; echo DONE-$((40+2))")
    before = until(id, ~r/N3\r?\n/)
    server_gone(ctx, id)
    assert alive?(pid)

    # The page is back before the machine is: it is waited for.
    assert :ok = Terminals.take_up(ctx.machine.id, id, viewer, @size, Process.get({:had, id}))
    Process.sleep(500)
    start_supervised!({LoopyardRunner.Link, ctx.link})

    out = before <> until(id, ~r/DONE-42\r?\n/)
    numbers = Regex.scan(~r/^N(\d+)\r?$/m, out, capture: :all_but_first) |> List.flatten()
    assert numbers == Enum.map(1..40, &Integer.to_string/1)
    assert shell_pid(id) == pid

    # A page loaded anew asks from earlier, and is given that much again.
    server_gone(ctx, id)
    start_supervised!({LoopyardRunner.Link, ctx.link})
    assert :ok = Terminals.take_up(ctx.machine.id, id, viewer, @size, 0)
    assert until(id, ~r/DONE-42\r?\n/) =~ "N1\r\nN2\r\n"
    assert shell_pid(id) == pid

    Terminals.close(id)
    eventually(fn -> not alive?(pid) end, "the shell ending with its terminal")
  end

  test "taking a shell up again meets the gate, and one the machine no longer has says so",
       ctx do
    {viewer, _, _} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    # One that is open here is not taken up a second time.
    assert {:error, :failed} = Terminals.take_up(ctx.machine.id, id, viewer, @size, 0)
    pid = shell_pid(id)
    server_gone(ctx, id)
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the machine linking again")

    assert {:error, :not_owner} =
             Terminals.take_up(ctx.machine.id, id, member_viewer(), @size, 0)

    assert {:error, :unknown_machine} = Terminals.take_up("nowhere", id, viewer, @size, 0)
    assert {:error, :failed} = Terminals.take_up(ctx.machine.id, id, viewer, @size, -1)
    assert alive?(pid)

    # Never opened, or ended since: said, and nothing is left open.
    assert :ok = Terminals.take_up(ctx.machine.id, "never-opened", viewer, @size, 0)
    assert ended("never-opened") == :not_kept
    assert Terminals.words(:not_kept, "Mini") == "Mini no longer has that shell."

    assert :ok = Terminals.take_up(ctx.machine.id, id, viewer, @size, 0)
    assert shell_pid(id) == pid
    Terminals.close(id)
    eventually(fn -> not alive?(pid) end, "the shell ending with its terminal")
  end

  test "a member, an unknown machine, a signed-out device and the switch off are refused", ctx do
    assert {:error, :not_owner} = Terminals.open(ctx.machine.id, member_viewer(), @size)

    {viewer, person, _} = owner_viewer()
    assert {:error, :unknown_machine} = Terminals.open("nope", viewer, @size)

    assert {:error, :signed_out} =
             Terminals.open(ctx.machine.id, {:person, person.id, "gone"}, @size)

    :ok = Machines.set_terminal(ctx.machine.id, false, person)
    on_exit(fn -> Machines.set_terminal(ctx.machine.id, true, owner()) end)
    assert {:error, :off} = Terminals.open(ctx.machine.id, viewer, @size)
    assert Terminals.count(ctx.machine.id) == 0

    # Only an owner turns it on again.
    {member, _, _} = TestSession.device("Terminal member", "member")
    assert {:error, _} = Machines.set_terminal(ctx.machine.id, true, member)
    :ok = Machines.set_terminal(ctx.machine.id, true, person)
    assert {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    Terminals.close(id)
  end

  test "turning the switch off ends an open terminal at once, shell and all", ctx do
    {viewer, person, _} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    pid = shell_pid(id)
    assert alive?(pid)

    :ok = Machines.set_terminal(ctx.machine.id, false, person)
    on_exit(fn -> Machines.set_terminal(ctx.machine.id, true, owner()) end)
    assert ended(id) == :off
    eventually(fn -> not alive?(pid) end, "the shell gone")
  end

  test "signing the device out ends its terminal", ctx do
    {viewer, _person, device} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    pid = shell_pid(id)

    People.remove_device(device.id)
    assert ended(id) == :signed_out
    eventually(fn -> not alive?(pid) end, "the shell gone")
  end

  test "removing the machine ends its terminals", ctx do
    {viewer, _, _} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    pid = shell_pid(id)

    Machines.remove(ctx.machine.id)
    assert ended(id) in [:removed, :link, :offline]
    eventually(fn -> not alive?(pid) end, "the shell gone")
  end

  test "a viewer gone for longer than the grace ends it; one back in time keeps it", ctx do
    {viewer, _, _} = owner_viewer()
    test = self()

    holder =
      spawn(fn ->
        {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
        send(test, {:id, id})
        Process.sleep(:infinity)
      end)

    id = receive(do: ({:id, id} -> id))
    Process.exit(holder, :kill)
    Process.sleep(100)
    # Taken back in time, by the same device: the same shell.
    assert {:ok, _size} = Terminals.attach(id, viewer)
    type(id, "echo STILL-HERE")
    until(id, ~r/STILL-HERE\r?\n/)

    # Not by anyone else.
    assert {:error, :gone} = Terminals.attach(id, member_viewer())

    gone =
      spawn(fn ->
        {:ok, other} = Terminals.open(ctx.machine.id, viewer, @size)
        send(test, {:other, other})
        Process.sleep(:infinity)
      end)

    other = receive(do: ({:other, other} -> other))
    Process.exit(gone, :kill)

    eventually(
      fn -> Enum.all?(Terminals.list(), &(&1.id != other)) end,
      "the away terminal ending"
    )

    assert {:error, :gone} = Terminals.attach(other, viewer)
    Terminals.close(id)
  end

  test "one whose viewer has no room, or whose shell does not read, holds no old code", ctx do
    {viewer, _, _} = owner_viewer()
    {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    type(id, "stty raw -echo; yes MANY | head -c 1500000; echo; echo ALL-OF-IT; sleep 60")
    [{session, _}] = Registry.lookup(Loopyard.Terminals.Registry, id)
    # Nothing of it is said to be taken.
    eventually(fn -> :sys.get_state(session).held != nil end, "the output held")
    send(:sys.get_state(session).writer, {:in, :binary.copy("x", 4_000_000)})
    Process.sleep(500)

    taken_again(Loopyard.Terminals.Session)
    # It goes on from there, and nothing is lost.
    out = all_of_it(id, [], "")
    assert length(Regex.scan(~r{MANY\n}, out)) == 300_000
    Terminals.close(id)
    ended?(id)
  end

  # As `until/2`, looking only at the end of so much.
  defp all_of_it(id, parts, last) do
    if last =~ ~r/ALL-OF-IT\r?\n$/ do
      IO.iodata_to_binary(Enum.reverse(parts))
    else
      assert_receive {:terminal, ^id, {:out, bytes}}, 20_000
      Terminals.taken(id, byte_size(bytes))
      tail = last <> bytes
      all_of_it(id, [bytes | parts], binary_slice(tail, max(byte_size(tail) - 20, 0), 20))
    end
  end

  defp ended?(id),
    do: eventually(fn -> Enum.all?(Terminals.list(), &(&1.id != id)) end, "the terminal ending")

  test "no more than eight are open on a machine at once", ctx do
    {viewer, _, _} = owner_viewer()
    max = Terminals.max_per_machine()
    assert max == 8

    ids =
      for _ <- 1..max do
        {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
        id
      end

    assert {:error, :busy} = Terminals.open(ctx.machine.id, viewer, @size)
    Terminals.close(hd(ids))
    eventually(fn -> Terminals.count(ctx.machine.id) < max end, "a place free")
    assert {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
    Enum.each([id | tl(ids)], &Terminals.close/1)
  end

  test "each open and end is logged with who and where, never a byte of the shell", ctx do
    {viewer, _, _} = owner_viewer()
    word = "pangolin-#{System.unique_integer([:positive])}"

    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log([level: :info], fn ->
        {:ok, id} = Terminals.open(ctx.machine.id, viewer, @size)
        type(id, "echo #{word}")
        until(id, ~r/#{word}\r?\n/)
        Terminals.close(id)
        eventually(fn -> Terminals.count(ctx.machine.id) == 0 end)
        Process.sleep(100)
      end)

    assert log =~
             ~r/terminal \S+ opened on #{ctx.machine.name} \(#{ctx.machine.id}\) by Terminal owner/

    assert log =~ ~r/terminal \S+ on #{ctx.machine.name} .* ended after \d+s: closed/
    refute log =~ word
  end

  test "a machine that says it has no shell, or was set up without one, is refused", ctx do
    {viewer, _, _} = owner_viewer()

    for {said, reason} <- [{"unsupported", :unsupported}, {"refused", :refused_here}] do
      Machines.learned(ctx.machine.id, &Map.put(&1, "services", %{"shell" => said}))
      eventually(fn -> Terminals.service(ctx.machine.id) == said end)
      assert {:error, ^reason} = Terminals.open(ctx.machine.id, viewer, @size)
    end

    # A runner from before services were said counts as allowing.
    Machines.learned(ctx.machine.id, &Map.delete(&1, "services"))
    eventually(fn -> Machines.facts(ctx.machine.id)["services"] == nil end)
    assert Terminals.service(ctx.machine.id) == "available"
    assert :ok = Terminals.gate(ctx.machine.id, viewer)
  end

  test "a machine started with --no-shell refuses it itself, whatever the server says", ctx do
    {viewer, _, _} = owner_viewer()
    # What the server knows says available; the runner's own start says no.
    Machines.learned(ctx.machine.id, &Map.put(&1, "services", %{"shell" => "available"}))
    eventually(fn -> Terminals.service(ctx.machine.id) == "available" end)
    Application.put_env(:loopyard_runner, :refused, ["shell"])
    assert {:error, :refused_here} = Terminals.open(ctx.machine.id, viewer, @size)
  end

  test "the machine reports what it offers in its facts", ctx do
    eventually(fn -> is_map(Machines.facts(ctx.machine.id)["services"]) end)

    services = Machines.facts(ctx.machine.id)["services"]
    assert services["shell"] == "available"
    # This Mac's Screen Sharing, as it is now (`Loopyard.ScreensTest`).
    assert services["screen"] in ["available", "off"]
  end

  test "a machine cannot open a shell: the server takes no stream a runner opens" do
    runner = GenServer.call(LoopyardRunner.Link, :peer)

    for open <- [{:service, "shell", "x", %{rows: 24, cols: 80}}, {:service, "screen", "y", %{}}] do
      assert {:error, {:refused, :not_understood}} = Tether.Stream.open(runner, open)
    end
  end

  test "this Mac's command line opens one by machine name, through the server's socket", ctx do
    {:ok, socket} =
      :gen_tcp.connect({:local, Local.socket()}, 0, [:binary, packet: 4, active: false], 2_000)

    :ok = :gen_tcp.send(socket, ["o", String.upcase(ctx.machine.name), 0, "30", 0, "90"])
    assert {:ok, "k"} = :gen_tcp.recv(socket, 0, 20_000)
    :ok = :gen_tcp.send(socket, ["d", "stty size; exit 4\r"])

    read = fn read, acc ->
      case :gen_tcp.recv(socket, 0, 20_000) do
        {:ok, "d" <> bytes} -> read.(read, acc <> bytes)
        {:ok, <<"x", status::32-signed>>} -> {status, acc}
        other -> {other, acc}
      end
    end

    assert {4, out} = read.(read, "")
    assert out =~ "30 90"

    # An unknown name is answered with the machines there are.
    {:ok, socket} =
      :gen_tcp.connect({:local, Local.socket()}, 0, [:binary, packet: 4, active: false], 2_000)

    :ok = :gen_tcp.send(socket, ["o", "no-such-mac", 0, "24", 0, "80"])
    assert {:ok, "n" <> text} = :gen_tcp.recv(socket, 0, 5_000)
    assert text =~ "There is no machine called \"no-such-mac\""
    assert text =~ ctx.machine.name
  end

  test "the command line meets the same gate", ctx do
    :ok = Machines.set_terminal(ctx.machine.id, false, owner())
    on_exit(fn -> Machines.set_terminal(ctx.machine.id, true, owner()) end)

    {:ok, socket} =
      :gen_tcp.connect({:local, Local.socket()}, 0, [:binary, packet: 4, active: false], 2_000)

    :ok = :gen_tcp.send(socket, ["o", ctx.machine.id, 0, "24", 0, "80"])
    assert {:ok, "n" <> text} = :gen_tcp.recv(socket, 0, 5_000)
    assert text =~ "Terminal is turned off for #{ctx.machine.name}"
    assert Local.find("x") |> elem(0) == :error
    %File.Stat{mode: mode} = File.stat!(Local.socket())
    assert Bitwise.band(mode, 0o077) == 0
  end

  test "nothing typed or shown crosses the machine link in the clear" do
    word = "quokka-#{System.unique_integer([:positive])}"
    stop_supervised!(LoopyardRunner.Link)
    {machine, link} = joined("wire-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    proxy =
      start_supervised!({RecordingProxy, {"127.0.0.1", Loopyard.RunnerLink.link_port()}},
        id: :proxy
      )

    opts = Keyword.put(link, :link, RecordingProxy.address(proxy))
    start_supervised!({LoopyardRunner.Link, opts}, id: :wired)
    eventually(fn -> Machines.attached?(machine.id) end, "the wired machine attaching")

    {viewer, _, _} = owner_viewer()
    {:ok, id} = Terminals.open(machine.id, viewer, @size)
    type(id, "echo #{word}-$((1+1))")
    until(id, ~r/#{word}-2/)
    Terminals.close(id)
    eventually(fn -> Terminals.count(machine.id) == 0 end)

    %{up: up, down: down} = RecordingProxy.bytes(proxy)
    assert byte_size(up) > 1_000 and byte_size(down) > 1_000

    for {way, bytes} <- [up: up, down: down] do
      refute String.contains?(bytes, word), "the word crossed #{way} in the clear"
      refute String.contains?(bytes, Base.encode64(word)), "the word crossed #{way} as base64"
    end
  end
end
