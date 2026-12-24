defmodule Loopyard.Deploy do
  @moduledoc """
  The running server takes new code without dropping its links.

  A new packed program, run as `loopyard server take` (`bin/live deploy`
  does), asks the server beside it, over `deploy.sock` in the home, to take
  its build. This process answers, and does it:

    1. compares the two builds (`Loopyard.Deploy.Plan`): taken as it runs,
       or the reasons it needs a restart, which is then left to the asker
    2. gets ready: the new code beside the old, old code of the deploy
       before gone (`Loopyard.Deploy.Switch.free/2`)
    3. switches code, state and files at once (`Loopyard.Deploy.Switch`)
    4. tries it for ten seconds (`Loopyard.Deploy.Trial`,
       `Loopyard.Deploy.Alive.check/1`)
    5. says it is good: the new program takes the installed one's place;
       or goes back, and says why

  Only the user Loopyard runs as is answered (`Loopyard.LocalPeer`, beside
  the socket's own mode). The files' migrate steps and the
  rehearsal of conversions run in the asking program
  (`Loopyard.Deploy.Client`): it has the new code, and is not the server.

  The design, and what is never taken this way: docs/loopyard-v2.md, "The
  server takes new code without dropping its links".

  This process does not depend on the parts it replaces, and none of the
  modules that judge a deploy is replaced by one.
  """
  use GenServer
  require Logger

  alias Loopyard.{Format, LocalPeer, Snapshot}
  alias Loopyard.Deploy.{Alive, Loop, Manifest, Plan, Record, Switch, Trial}

  # Fetched while nobody waits on them; the rest is the plan's to say.
  @free_ms 30_000
  @trial_ms 10_000
  # The asker gives up on a step itself before this (`Client`).
  @ask_ms 5_000
  @back_ms 30_000
  # A program that has served this long is good: only then do the copies of
  # earlier ones go (`LoopyardRunner.Programs`), so one that does not get
  # that far finds the program before it as it left it.
  @served_ms 10 * 60_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Where the server listens for a build to take."
  def socket, do: Loopyard.path("deploy.sock")

  @doc "The folder the build this VM started from is unpacked in."
  def root do
    case :code.lib_dir(:loopyard) do
      dir when is_list(dir) -> dir |> List.to_string() |> Path.dirname() |> Path.dirname()
      _ -> nil
    end
  end

  # --- server ---

  @impl true
  def init(opts) do
    # The builds taken before this start: this VM runs the program's own.
    File.rm_rf(Loopyard.path("taken"))
    manifest = (root = root()) && Manifest.read(root)
    path = Keyword.get(opts, :path, socket())
    File.rm(path)

    case :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false, packet: 4]) do
      {:ok, listener} ->
        File.chmod(path, 0o600)
        me = self()
        spawn_link(fn -> accept(listener, me) end)

      {:error, reason} ->
        Logger.warning("new code cannot be taken as it runs: #{inspect(reason)}")
    end

    {:ok, %{manifest: manifest, taking: nil, tidy: nil, clearing: nil}, {:continue, :started}}
  end

  @impl true
  def handle_continue(:started, state) do
    Record.started(LoopyardRunner.Upgrade.own(), Snapshot.read(Loopyard.home()) || %{})
    Process.send_after(self(), :prove, @trial_ms)
    {:noreply, tidy_later(state)}
  end

  # The home's files, brought up to this build as it started, stay once
  # the server has shown it works.
  @impl true
  def handle_info(:prove, state) do
    if match?(%{"state" => "trying"}, Snapshot.read(Loopyard.home())) and state.taking == nil do
      case Alive.check(Alive.look()) do
        :ok ->
          Format.good(Loopyard.home())

        {:error, text} ->
          Logger.warning("the home's new format is not kept for good yet: #{text}")
          Process.send_after(self(), :prove, @trial_ms)
      end
    end

    {:noreply, state}
  end

  def handle_info({:take, caller}, %{taking: nil} = state) do
    me = self()
    # The new one waits for what it needs gone itself.
    if state.clearing, do: Process.exit(state.clearing, :kill)
    {pid, ref} = spawn_monitor(fn -> receive(do: (:go -> serve(caller, me, state.manifest))) end)
    :gen_tcp.controlling_process(caller, pid)
    send(pid, :go)
    {:noreply, %{state | taking: ref, clearing: nil}}
  end

  def handle_info({:take, caller}, state) do
    # Said once it has asked: closed before that, it would never read it.
    pid =
      spawn(fn ->
        receive(do: (:go -> :gen_tcp.recv(caller, 0, 5_000)))
        say(caller, %{"done" => "busy", "why" => ["Another build is being taken now."]})
        :gen_tcp.close(caller)
      end)

    :gen_tcp.controlling_process(caller, pid)
    send(pid, :go)
    {:noreply, state}
  end

  # What still runs the code that was left moves on, so none of it is there
  # for the next. A move may hold some for long: the next does not wait for
  # this.
  def handle_info({:clear, modules}, state),
    do: {:noreply, %{state | clearing: spawn(fn -> Switch.free(modules, 60_000) end)}}

  def handle_info({:now, manifest}, state),
    do: {:noreply, tidy_later(%{state | manifest: manifest})}

  def handle_info({:tidy, ref}, %{tidy: ref} = state) do
    spawn(fn ->
      LoopyardRunner.Programs.prune(System.get_env("LOOPYARD_EXE"))
      LoopyardRunner.Programs.tidy(Loopyard.path("runner"))
    end)

    {:noreply, %{state | tidy: nil}}
  end

  # It crashed on the way: nothing is known of what runs now. The asker
  # sees its line close, and starts the server again.
  def handle_info({:DOWN, ref, _, _, reason}, %{taking: ref} = state) do
    if reason != :normal,
      do: Logger.error("taking new code failed: #{Exception.format_exit(reason)}")

    Trial.finish()
    {:noreply, %{state | taking: nil}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # Counted from the last program taken. A checkout has none to tidy.
  defp tidy_later(%{manifest: nil} = state), do: state

  defp tidy_later(state) do
    ref = make_ref()
    Process.send_after(self(), {:tidy, ref}, @served_ms)
    %{state | tidy: ref}
  end

  defp accept(listener, me) do
    case :gen_tcp.accept(listener) do
      {:ok, caller} ->
        :gen_tcp.controlling_process(caller, me)
        send(me, {:take, caller})
        accept(listener, me)

      {:error, _closed} ->
        :ok
    end
  end

  # --- one asker ---

  defp serve(caller, server, manifest) do
    with true <- LocalPeer.same_user?(caller),
         {:ok, text} <- :gen_tcp.recv(caller, 0, 5_000),
         {:ok, %{"take" => %{"root" => root, "exe" => exe, "build" => build}}} <-
           JSON.decode(text) do
      began = now()
      from = LoopyardRunner.Upgrade.own()
      ask = fn what, ms -> ask(caller, what, ms) end
      {done, why, migrated} = take(%{root: root, exe: exe, build: build}, manifest, server, ask)

      record(done, why, migrated, {build, from}, now() - began)
      say(caller, %{"done" => done, "why" => why, "migrated" => migrated, "ms" => now() - began})

      Logger.info(
        "deploy of #{build}: #{done} in #{now() - began} ms#{Enum.map(why, &("; " <> &1))}"
      )

      :gen_tcp.close(caller)

      if done in ["taken", "back"],
        do: send(server, {:clear, Enum.uniq(ours(manifest) ++ ours(Manifest.read(root)))})
    end
  end

  defp ask(caller, what, ms) do
    n = System.unique_integer([:positive])

    case say(caller, Map.put(what, "n", n)) do
      :ok -> answer(caller, n, now() + ms)
      _ -> answer(caller, n, 0)
    end
  end

  # An answer to an earlier question, come too late, is not this one's.
  defp answer(caller, n, until) do
    with left when left > 0 <- until - now(),
         {:ok, text} <- :gen_tcp.recv(caller, 0, left),
         {:ok, answer} <- JSON.decode(text) do
      if answer["n"] == n, do: answer, else: answer(caller, n, until)
    else
      _ -> %{"error" => "the program being tried did not answer"}
    end
  end

  defp say(caller, map), do: :gen_tcp.send(caller, JSON.encode!(map))

  defp record("busy", _, _, _, _), do: :ok

  defp record(done, why, migrated, {build, from}, ms) do
    how = %{"taken" => "hot", "restart" => "restarting"}[done] || "back"

    Record.write(%{
      "how" => how,
      "build" => build,
      "from" => from,
      "why" => List.first(why),
      "migrated" => migrated,
      "ms" => ms
    })
  end

  # --- taking it ---

  # `{done, why, migrated}`: done is "taken", "restart", "back" (this one
  # was tried or could not be, and the server is as it was) or "unwell"
  # (it could not be put back: start the build on disk).
  defp take(_new, nil, _server, _ask),
    do: {"restart", ["this server was not started from a packed build"], nil}

  defp take(new, manifest, server, ask) do
    next = Manifest.read(new.root)

    alive = %{
      running: Enum.map(Map.keys(Alive.processes()), &Atom.to_string/1),
      holding: &Alive.holding/1,
      touched: fn from ->
        answer = ask.(%{"ask" => "ahead", "from" => from}, @ask_ms)
        %{bytes: answer["bytes"] || 1_000_000_000, kept_by: answer["kept_by"] || []}
      end
    }

    with {:next, %{}} <- {:next, next},
         {:exe, :ok} <- {:exe, placeable()},
         {:hot, plan} <- Plan.of(manifest, next, alive),
         :ok <- well(),
         {:ok, dir} <- copy(new, next),
         switch = switch(plan, dir, ask),
         :ok <- free(switch) do
      tried(switch, plan, dir, new, next, server, manifest)
    else
      {:next, _} -> {"restart", ["the new program does not say what it is made of"], nil}
      {:exe, text} -> {"restart", [text], nil}
      {:restart, why} -> {"restart", why, nil}
      {:error, text} -> {"restart", [text], nil}
    end
  end

  # A server that does not pass its own check cannot show new code works.
  defp well do
    with {:error, text} <- Alive.check(Alive.look()),
         do: {:error, "the server was not well before it: #{text}"}
  end

  defp free(switch) do
    with {:held, who} <- Switch.free(Switch.modules(switch), @free_ms) do
      {:error,
       "code of the deploy before is still in use by #{Enum.join(Enum.take(who, 3), ", ")}"}
    end
  end

  defp tried(switch, plan, dir, new, next, server, manifest) do
    before = Alive.look()
    Trial.begin(self(), ours(manifest) ++ ours(next))

    case Switch.over(switch) do
      {:ok, kept} ->
        migrated = if plan.migrate or plan.convert != [], do: "ran"
        paths(dir, false)

        with :ok <- trial(before, now() + @trial_ms),
             :ok <- place(new) do
          Trial.finish()
          let_go()
          System.put_env("LOOPYARD_BUILD", new.build)
          paths(dir, true)
          Format.good(Loopyard.home())
          prune(dir)
          send(server, {:now, next})
          # The machines are offered the new runner code in turns.
          send(Loopyard.Updates, {:fleet, :build})
          {"taken", [], migrated}
        else
          {:error, why} -> back(switch, kept, why, before, migrated)
        end

      {:untouched, why} ->
        Trial.finish()
        let_go()
        {"back", [why], if(plan.migrate, do: "undone")}

      {:lost, why} ->
        Trial.finish()
        let_go()
        {"unwell", [why], nil}
    end
  end

  # Until `until`: told of a crash or a callback held, or finding that the
  # server does not work, is the end of it.
  defp trial(before, until) do
    receive do
      {:trial, {:held, pid, _module, text}} ->
        held(pid)
        {:error, text}

      {:trial, {:crashed, text}} ->
        {:error, text}
    after
      500 ->
        with :ok <- Alive.check(before) do
          if now() < until, do: trial(before, until), else: :ok
        end
    end
  end

  defp back(switch, kept, why, _before, migrated) do
    Logger.warning("the new code is gone back from: #{why}")
    old = Process.get(:paths)

    result = Switch.back(switch, kept, &holding/0)
    Trial.finish()
    let_go()
    unpath(old)

    with :ok <- result, :ok <- settled(5) do
      {"back", [why], migrated && "undone"}
    else
      {:error, text} -> {"unwell", [why, text], nil}
    end
  end

  # The links are compared with now, not before: one that dropped under
  # the new code is back in a moment by itself.
  defp settled(left) do
    case Alive.check(Alive.look()) do
      :ok -> :ok
      _ when left > 0 -> Process.sleep(1_000) && settled(left - 1)
      error -> error
    end
  end

  # --- processes held in a callback ---

  defp held(pid), do: Process.put(:held, Enum.uniq([pid | Process.get(:held, [])]))

  # Every one held so far.
  defp holding do
    receive do
      {:trial, {:held, pid, _, _}} ->
        held(pid)
        holding()

      {:trial, {:crashed, _}} ->
        holding()
    after
      0 -> Process.get(:held, [])
    end
  end

  # The code is what it is to be: each runs its callback again.
  defp let_go do
    for pid <- holding(), do: send(pid, {:deploy, self(), :back})
    Process.delete(:held)
    :ok
  end

  # --- the new build's code, and where it is found ---

  # Only what is ours, beside whatever else the home keeps; the program's
  # own folder is cleaned up by the launcher of a later build.
  defp copy(new, next) do
    dir = Loopyard.path(["taken", new.build])
    File.rm_rf!(dir)
    File.mkdir_p!(Path.join(dir, "lib"))
    File.chmod!(Loopyard.path("taken"), 0o700)

    for app <- Map.keys(next["ours"]) do
      [from] = Path.wildcard(Path.join([new.root, "lib", app <> "-*"]))
      File.cp_r!(from, Path.join([dir, "lib", Path.basename(from)]))
    end

    [from] = Path.wildcard(Path.join([new.root, "releases", "*", "consolidated"]))
    File.cp_r!(from, Path.join(dir, "consolidated"))
    {:ok, dir}
  rescue
    error in [File.CopyError, File.Error, MatchError] ->
      {:error, "the new code could not be copied: #{Exception.message(error)}"}
  end

  defp switch(plan, dir, ask) do
    home = Loopyard.home()

    # Code is loaded as it is first used: all of what changes is loaded
    # now, so nothing is loaded from the wrong build later.
    for app <- ours_apps(dir),
        beam <- beams(List.to_string(:code.lib_dir(app)) <> "/ebin"),
        do: ensure(beam)

    now =
      Map.merge(
        Map.new(
          Path.wildcard(Path.join(dir, "lib/*/ebin/*.beam")),
          &{Path.basename(&1, ".beam"), &1}
        ),
        Map.new(plan.protocols, &{&1, Path.join([dir, "consolidated", &1 <> ".beam"])})
      )

    new = Enum.uniq(plan.changed ++ plan.added ++ plan.protocols)
    old = Enum.uniq(plan.changed ++ plan.removed ++ (plan.protocols -- plan.added))

    %{
      new: for(name <- new, do: code(name, now[name])),
      old: for(name <- old, file = where(name), do: code(name, file)),
      added: Enum.map(plan.added, &String.to_atom/1),
      removed: Enum.map(plan.removed, &String.to_atom/1),
      convert:
        for c <- plan.convert, module = String.to_atom(c.module) do
          %{module: module, from: c.from, to: c.to, pids: Alive.of(module)}
        end,
      pids: &Alive.of/1,
      writers: for({m, pids} <- Alive.processes(), writes?(m), pid <- pids, do: pid),
      migrate: if(plan.migrate, do: fn -> answered(ask.(%{"ask" => "migrate"}, @ask_ms)) end),
      restore: fn ->
        with {:error, _} <- answered(ask.(%{"ask" => "back"}, @back_ms)),
             do: Snapshot.restore(home)
      end,
      rehearse: fn kept ->
        states = Base.encode64(Switch.to_rehearse(kept))
        answered(ask.(%{"ask" => "rehearse", "states" => states}, @ask_ms))
      end
    }
  end

  defp answered(%{"ok" => true}), do: :ok
  defp answered(%{"error" => text}), do: {:error, text}

  defp writes?(module), do: module != __MODULE__ and Loopyard.StateVersion.of(module) != nil

  defp code(name, file), do: {String.to_atom(name), file, File.read!(file)}

  defp where(name) do
    case :code.where_is_file(String.to_charlist(name <> ".beam")) do
      :non_existing -> nil
      file -> List.to_string(file)
    end
  end

  defp beams(ebin), do: Path.wildcard(Path.join(ebin, "*.beam"))

  defp ensure(beam),
    do: beam |> Path.basename(".beam") |> String.to_atom() |> :code.ensure_loaded()

  defp ours(manifest),
    do: manifest |> Manifest.modules() |> Map.keys() |> Enum.map(&String.to_atom/1)

  defp ours_apps(dir) do
    for lib <- Path.wildcard(Path.join(dir, "lib/*")),
        do: lib |> Path.basename() |> String.split("-") |> hd() |> String.to_atom()
  end

  # Where files of ours are found: pages' stylesheet and scripts at once,
  # the runner code the machines are offered (in the kernel's folder) only
  # when the build is good.
  defp paths(dir, good?) do
    had =
      for app <- ours_apps(dir),
          app != :loopyard_kernel or good?,
          was = :code.lib_dir(app),
          is_list(was) do
        [new] = Path.wildcard(Path.join([dir, "lib", "#{app}-*", "ebin"]))
        :code.replace_path(app, String.to_charlist(new))
        {app, was ++ ~c"/ebin"}
      end

    consolidated =
      for path <- :code.get_path(), Path.basename(List.to_string(path)) == "consolidated" do
        :code.del_path(path)
        path
      end

    :code.add_patha(String.to_charlist(Path.join(dir, "consolidated")))
    unless good?, do: Process.put(:paths, {had, consolidated, dir})
    fresh()
  end

  defp unpath({had, consolidated, dir}) do
    for {app, was} <- had, do: :code.replace_path(app, was)
    :code.del_path(String.to_charlist(Path.join(dir, "consolidated")))
    for path <- consolidated, do: :code.add_patha(path)
    fresh()
    File.rm_rf(dir)
    :ok
  end

  # The names of the stylesheet and scripts are read again, loops go round
  # to the code there is now, and every open page is mounted again, over
  # the connection it has.
  defp fresh do
    LoopyardWeb.Endpoint.config_change([], [])
    Loop.nudge()
    for pid <- Alive.pages(), do: spawn(fn -> again(pid) end)
    :ok
  end

  defp again(pid) do
    %{socket: socket} = :sys.get_state(pid, 5_000)

    # A page inside another comes back with it. One in the middle of
    # sending a file keeps on: it has the new code at its next message.
    if socket.parent_pid == nil and not sending?(socket),
      do: GenServer.stop(pid, {:shutdown, :new_code}, 5_000)
  catch
    :exit, _ -> :ok
  end

  defp sending?(%{assigns: %{uploads: uploads}}) when is_map(uploads) do
    Enum.any?(uploads, fn
      {_, %{entries: entries}} -> Enum.any?(entries, &(not &1.done?))
      _ -> false
    end)
  end

  defp sending?(_socket), do: false

  # --- the program on disk ---

  defp placeable do
    exe = System.get_env("LOOPYARD_EXE")

    with true <- is_binary(exe) and File.regular?(exe),
         {:ok, %{access: :read_write}} <- File.stat(Path.dirname(exe)) do
      :ok
    else
      _ -> "the installed program cannot be replaced here"
    end
  end

  # The installed program is the build that proved itself, from now on: what
  # starts the server again, and what this machine's runner is started from.
  defp place(new) do
    exe = System.get_env("LOOPYARD_EXE")
    temp = exe <> ".new"

    if Path.expand(new.exe) != Path.expand(exe) do
      File.cp!(new.exe, temp)
      File.chmod!(temp, 0o755)
      File.rename!(temp, exe)
    end

    :ok
  rescue
    error in [File.CopyError, File.Error, File.RenameError] ->
      {:error, "the installed program could not be replaced: #{Exception.message(error)}"}
  end

  defp prune(dir) do
    for other <- Path.wildcard(Loopyard.path(["taken", "*"])), other != dir, do: File.rm_rf(other)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
