defmodule Loopyard.Deploy.SwitchTest do
  # Code, state and files switched under live processes, and taken back.
  # The modules are compiled here, twice each: what a deploy finds on disk.
  use ExUnit.Case, async: false

  alias Loopyard.Deploy.{Switch, Trial}

  @was """
  defmodule Loopyard.SwitchHeld do
    use GenServer
    use Loopyard.StateVersion, version: 1, keys: [:n]
    def init(n), do: {:ok, %{n: n}}
    def handle_call(:look, _, state), do: {:reply, {:was, state}, state}
    def handle_call(:add, _, state), do: {:reply, :ok, %{state | n: state.n + 1}}
    def handle_info(_, state), do: {:noreply, state}
  end
  """

  @now """
  defmodule Loopyard.SwitchHeld do
    use GenServer
    use Loopyard.StateVersion, version: 2, keys: [:count, :unit], converts: [1]
    def init(n), do: {:ok, %{count: n, unit: :steps}}
    def handle_call(:look, _, state), do: {:reply, {:now, state}, state}
    def handle_call(:add, _, state), do: ADD
    def handle_info(_, state), do: {:noreply, state}
    def code_change(1, %{n: n}, _) do
      if n == 13, do: raise("thirteen")
      {:ok, %{count: n, unit: :steps}}
    end
    def code_change({:down, 1}, state, _kept), do: {:ok, %{n: state.count}}
  end
  """

  @module Loopyard.SwitchHeld

  setup do
    on_exit(fn ->
      Trial.finish()
      :code.purge(@module)
      :code.delete(@module)
      :code.purge(@module)
    end)

    was = compile(@was)
    now = compile(String.replace(@now, "ADD", "{:reply, :ok, %{state | count: state.count + 1}}"))
    load(was)
    {:ok, was: was, now: now}
  end

  defp compile(text) do
    Code.put_compiler_option(:ignore_module_conflict, true)
    [{module, beam}] = Code.compile_string(text)
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    {module, "/nowhere/#{module}.beam", beam}
  after
    Code.put_compiler_option(:ignore_module_conflict, false)
  end

  defp load({module, file, beam}),
    do: {:module, _} = :code.load_binary(module, String.to_charlist(file), beam)

  defp start(n) do
    {:ok, pid} = GenServer.start(@module, n)
    on_exit(fn -> Process.exit(pid, :kill) end)
    pid
  end

  defp switch(ctx, pids, more \\ %{}) do
    Map.merge(
      %{
        new: [ctx.now],
        old: [ctx.was],
        added: [],
        removed: [],
        convert: [%{module: @module, from: 1, to: 2, pids: pids}],
        pids: fn _ -> pids end,
        writers: [],
        migrate: nil,
        restore: nil,
        rehearse: nil
      },
      more
    )
  end

  defp look(pid), do: GenServer.call(pid, :look)

  test "state converts, in the same process, and back with what it did since", ctx do
    pid = start(5)
    s = switch(ctx, [pid])
    assert {:ok, kept} = Switch.over(s)
    assert look(pid) == {:now, %{count: 5, unit: :steps}}
    assert GenServer.call(pid, :add) == :ok

    assert Switch.back(s, kept, fn -> [] end) == :ok
    assert look(pid) == {:was, %{n: 6}}
  end

  test "suspend, migrate, rehearse, load: in that order", ctx do
    pid = start(1)
    me = self()

    seen = fn what ->
      fn ->
        {:status, _, _, [_, how | _]} = :sys.get_status(pid)
        send(me, {what, how, @module.module_info(:md5)})
        :ok
      end
    end

    was = @module.module_info(:md5)
    rehearse = seen.(:rehearse)

    s =
      switch(ctx, [pid], %{
        migrate: seen.(:migrate),
        restore: fn -> :ok end,
        rehearse: fn [%{state: %{n: 1}}] -> rehearse.() end
      })

    assert {:ok, _} = Switch.over(s)

    assert {:messages, [{:migrate, :suspended, ^was}, {:rehearse, :suspended, ^was}]} =
             Process.info(self(), :messages)
  end

  test "a conversion that raises leaves every process, the code and the files as they were",
       ctx do
    good = start(7)
    bad = start(13)
    me = self()

    s =
      switch(ctx, [good, bad], %{
        migrate: fn -> send(me, :migrated) && :ok end,
        restore: fn -> send(me, :restored) && :ok end
      })

    assert {:untouched, text} = Switch.over(s)
    assert text =~ "Loopyard.SwitchHeld could not convert its state: thirteen"
    assert_received :migrated
    assert_received :restored
    assert look(good) == {:was, %{n: 7}}
    assert look(bad) == {:was, %{n: 13}}
  end

  test "a rehearsal finds it before any code is loaded", ctx do
    pid = start(13)
    was = @module.module_info(:md5)

    s =
      switch(ctx, [pid], %{
        rehearse: fn kept ->
          states = Switch.to_rehearse(kept)
          # The new program's VM has the new code; here it is loaded for it.
          assert @module.module_info(:md5) == was
          assert is_binary(states)
          {:error, "it raised"}
        end
      })

    assert Switch.over(s) == {:untouched, "it raised"}
    assert @module.module_info(:md5) == was
    refute :erlang.check_old_code(@module)
    assert look(pid) == {:was, %{n: 13}}
  end

  test "rehearsed/1 converts copies and says what fails", ctx do
    kept = fn n -> [%{module: @module, from: 1, state: %{n: n}, tables: []}] end
    :code.purge(@module)
    load(ctx.now)
    assert Switch.rehearsed(Switch.to_rehearse(kept.(1))) == :ok
    assert {:error, text} = Switch.rehearsed(Switch.to_rehearse(kept.(13)))
    assert text =~ "thirteen"
  end

  test "a migrate step that fails: nothing is loaded and the files are restored", ctx do
    pid = start(1)
    me = self()

    s =
      switch(ctx, [pid], %{
        migrate: fn -> {:error, "no room"} end,
        restore: fn -> send(me, :restored) && :ok end
      })

    assert Switch.over(s) == {:untouched, "no room"}
    assert_received :restored
    assert look(pid) == {:was, %{n: 1}}
  end

  test "files that cannot be restored are said to be lost, not passed over", ctx do
    s =
      switch(ctx, [start(1)], %{
        migrate: fn -> {:error, "no room"} end,
        restore: fn -> {:error, "nor back"} end
      })

    assert Switch.over(s) == {:lost, "no room nor back"}
  end

  test "code that does not load changes nothing, whichever of the modules it is", ctx do
    pid = start(1)
    broken = {Loopyard.SwitchBroken, "/nowhere/b.beam", "not a beam"}
    assert {:untouched, text} = Switch.over(switch(ctx, [pid], %{new: [ctx.now, broken]}))
    assert text =~ "did not load"
    assert look(pid) == {:was, %{n: 1}}
  end

  test "old code still run by someone is waited for, and nobody is ended", ctx do
    {:ok, _} = Switch.over(switch(ctx, []))
    # A process inside a fun of the code before.
    load(ctx.was)
    me = self()

    [{holder, beam}] =
      Code.compile_string("""
      defmodule Loopyard.SwitchHolder do
        def wait(me), do: (send(me, :in); receive do :go -> :ok end)
      end
      """)

    pid = spawn(fn -> holder.wait(me) end)
    assert_receive :in
    load({holder, "/nowhere/h.beam", beam})
    assert {:held, [who]} = Switch.free([holder], 300)
    assert who =~ "Loopyard.SwitchHolder"
    assert Process.alive?(pid)
    send(pid, :go)
    assert Switch.free([holder], 1_000) == :ok
  end

  describe "on trial" do
    setup ctx do
      raises = compile(String.replace(@now, "ADD", ~s[(_ = state; raise "broken add")]))
      load(ctx.was)
      {:ok, raises: raises}
    end

    test "a callback that raises holds its process; back, the old code answers the caller",
         ctx do
      pid = start(5)
      s = switch(ctx, [pid], %{new: [ctx.raises]})
      Trial.begin(self(), [@module])
      assert {:ok, kept} = Switch.over(s)

      asker = Task.async(fn -> GenServer.call(pid, :add, 10_000) end)
      assert_receive {:trial, {:held, ^pid, @module, text}}
      assert text =~ "Loopyard.SwitchHeld.handle_call/3"
      assert text =~ "broken add"
      assert Process.alive?(pid)

      assert Switch.back(s, kept, fn -> [pid] end) == :ok
      Trial.finish()
      send(pid, {:deploy, self(), :back})

      # The same call, answered by the old code, with the state it had.
      assert Task.await(asker) == :ok
      assert look(pid) == {:was, %{n: 6}}
    end

    test "what a page is told never quotes the state", ctx do
      secret =
        compile(
          String.replace(@now, "ADD", "Map.fetch!(Map.put(state, :token, ~s[hush]), :none)")
        )

      load(ctx.was)
      pid = start(5)
      Trial.begin(self(), [@module])
      assert {:ok, _} = Switch.over(switch(ctx, [pid], %{new: [secret]}))
      Task.start(fn -> GenServer.call(pid, :add, 10_000) end)
      assert_receive {:trial, {:held, ^pid, @module, text}}
      assert text == "Loopyard.SwitchHeld.handle_call/3: KeyError"
    end

    test "the deploy itself gone: a held process ends as it would have", ctx do
      pid = start(5)
      deploy = spawn(fn -> Process.sleep(:infinity) end)
      Trial.begin(deploy, [@module])
      assert {:ok, _} = Switch.over(switch(ctx, [pid], %{new: [ctx.raises]}))
      ref = Process.monitor(pid)
      catch_exit(GenServer.call(pid, :add, 200))
      Process.exit(deploy, :kill)
      assert_receive {:DOWN, ^ref, _, _, {%RuntimeError{message: "broken add"}, _}}, 2_000
    end

    test "off trial a raise is a crash, as ever", ctx do
      pid = start(5)
      assert {:ok, _} = Switch.over(switch(ctx, [pid], %{new: [ctx.raises]}))
      ref = Process.monitor(pid)
      catch_exit(GenServer.call(pid, :add))
      assert_receive {:DOWN, ^ref, _, _, _}
    end

    test "a machine link's handler that raises is told, though its link goes on" do
      Trial.begin(self(), [__MODULE__])

      catch_error(:telemetry.span([:tether, :handler], %{what: :cast}, fn -> {crash(), %{}} end))

      assert_receive {:trial, {:crashed, text}}
      assert text =~ "for the test"
      Trial.finish()
      assert Enum.all?(:telemetry.list_handlers([]), &(&1.id != :loopyard_deploy))
    end

    test "a crash of anything with our code in it is told", _ctx do
      Trial.begin(self(), [__MODULE__])
      spawn(fn -> crash() end)
      assert_receive {:trial, {:crashed, text}}, 2_000
      assert text =~ "crash"
    end
  end

  defp crash, do: raise("for the test")
end
