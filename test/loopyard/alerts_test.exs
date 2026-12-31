defmodule Loopyard.AlertsTest do
  # From an agent (its Claude a stand-in) to what would be sent.
  use Loopyard.Case, async: false

  alias Loopyard.{Alerts, People, ServerKey, Store}
  alias Loopyard.Alerts.{Alert, Policy, Push, Rules}

  setup do
    {:ok, ana} = People.create("Ana #{System.unique_integer([:positive])}", "member")
    {:ok, bo} = People.create("Bo #{System.unique_integer([:positive])}", "member")

    on_exit(fn ->
      People.remove(ana.id)
      People.remove(bo.id)
    end)

    {:ok, ana: ana, bo: bo}
  end

  defp entry(agent) do
    Enum.find_value(:sys.get_state(Alerts).ledger.open, fn {_, e} -> agent.id in e.agents && e end)
  end

  # As if the wait before telling had passed.
  defp waited(agent) do
    eventually(fn -> entry(agent) end)

    :sys.replace_state(Alerts, fn state ->
      open = Map.new(state.ledger.open, fn {k, e} -> {k, %{e | since: e.since - 60_000}} end)
      put_in(state.ledger.open, open)
    end)

    send(Alerts, :tick)
  end

  # What is told of `agent`, or with an id, that it is withdrawn: another
  # test's agent may only now be going.
  defp about(agent, id \\ nil) do
    receive do
      {:alerts, out} ->
        Enum.find(out, fn
          {:send, _, %{agents: agents}, _} -> agent.id in agents
          {:withdraw, withdrawn, _} -> withdrawn == id
        end) || about(agent, id)
    after
      5_000 -> flunk("nothing was told")
    end
  end

  test "a question goes to whoever spoke last, and is taken back once answered", ctx do
    Loopyard.subscribe("test-alerts")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello", [], ctx.bo.id)
    eventually(fn -> Agents.get(agent.id).spoke == ctx.bo.id end)
    :ok = Agents.send_message(agent.id, "ask me", [], ctx.ana.id)
    eventually(fn -> match?([%{text: "Which color?"}], Agents.status(agent)[:asks]) end)
    refute_receive {:alerts, _}, 1_500

    waited(agent)
    ana = ctx.ana.id
    assert {:send, id, %{title: _, text: "Which color?"}, [^ana]} = about(agent)
    assert id in Alerts.told(ana)
    assert Alerts.told(ctx.bo.id) == []

    [%{id: ask}] = Agents.status(agent).asks
    :ok = Agents.answer(agent.id, ask, {:answers, %{"Which color?" => "Red"}})
    assert {:withdraw, ^id, [^ana]} = about(agent, id)
    assert Alerts.told(ana) == []
  end

  test "someone using that agent's page is not told, until they have left it", ctx do
    Loopyard.subscribe("test-alerts")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "ask me", [], ctx.ana.id)
    phone = page(ctx.ana.id, agent.id)
    desk = page(ctx.ana.id, agent.id)
    waited(agent)
    refute_receive {:alerts, _}, 1_500

    # Closed on one, still in use on the other.
    Process.exit(desk, :kill)
    refute_receive {:alerts, _}, 1_500

    send(phone, :left)
    assert {:send, _, _, [_]} = about(agent)
  end

  # A page of the agent, in use.
  defp page(person, agent) do
    test = self()

    page =
      spawn(fn ->
        Alerts.seen(person, agent)
        send(test, :open)
        receive do: (:left -> Alerts.left())
        Process.sleep(:infinity)
      end)

    on_exit(fn -> Process.exit(page, :kill) end)
    assert_receive :open
    page
  end

  test "not taken: it is tried again while it stands", ctx do
    Loopyard.subscribe("test-alerts")
    Application.put_env(:loopyard, :test_delivery_says, :later)
    on_exit(fn -> Application.delete_env(:loopyard, :test_delivery_says) end)
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "ask me", [], ctx.ana.id)
    waited(agent)
    assert {:send, id, _, _} = about(agent)
    send(Alerts, {:again, [id]})
    send(Alerts, :tick)
    assert {:send, ^id, _, _} = about(agent)
  end

  describe "the policy" do
    defp alert(agents),
      do: %Alert{kind: "finished", key: "k", title: "A", text: "", path: "/", agents: agents}

    test "a person's own choice, or as the rule has it", ctx do
      assert Policy.on?(Rules.Finished, ctx.ana)
      {:ok, ana} = People.choose_alert(ctx.ana.id, "finished", false)
      refute Policy.on?(Rules.Finished, ana)
      assert Policy.on?(Rules.NeedsAnswer, ana)

      assert Store.on_disk(Loopyard.Person) |> Enum.find(&(&1.id == ana.id)) |> Map.get(:alerts) ==
               %{"finished" => false}

      agent = agent(ctx)
      Store.update(Loopyard.Agent, agent.id, &%{&1 | spoke: ana.id})
      assert Policy.decide(alert([agent.id]), Rules.Finished, 0, 60_000, %{}) == :nobody
    end

    test "too soon, then told", ctx do
      agent = agent(ctx)
      Store.update(Loopyard.Agent, agent.id, &%{&1 | spoke: ctx.ana.id})
      assert Policy.decide(alert([agent.id]), Rules.Finished, 0, 29_000, %{}) == :later

      assert Policy.decide(alert([agent.id]), Rules.Finished, 0, 31_000, %{}) ==
               {:tell, [ctx.ana.id]}
    end

    test "an agent nobody here has spoken to is the owners'", ctx do
      owner = Loopyard.Case.owner()
      people = Policy.audience(alert([agent(ctx).id]))
      assert owner.id in Enum.map(people, & &1.id)
      refute ctx.ana.id in Enum.map(people, & &1.id)
    end
  end

  describe "the sender" do
    @sender 4_951
    @token String.duplicate("ab", 32)

    setup ctx do
      me = self()
      says = start_supervised!({Agent, fn -> {200, %{"gone" => []}} end})

      sender = fn conn, _opts ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)

        send(
          me,
          {:sender, conn.request_path, Plug.Conn.get_req_header(conn, "loopyard-signature"), body}
        )

        {status, answer} = Agent.get(says, & &1)
        Plug.Conn.send_resp(conn, status, Jason.encode!(answer))
      end

      start_supervised!(
        {Bandit, plug: sender, port: @sender, ip: {127, 0, 0, 1}, startup_log: false}
      )

      Application.put_env(:loopyard, :gateway, %{
        relay: "127.0.0.1:1",
        key: nil,
        shop: "http://127.0.0.1:#{@sender}"
      })

      on_exit(fn -> Application.delete_env(:loopyard, :gateway) end)

      {device, _} = People.add_device(ctx.ana, "LoopyardShell/1 iPhone", {127, 0, 0, 1})
      key = Base.encode64(:crypto.strong_rand_bytes(32))
      {:ok, address} = Push.address(%{"token" => @token, "key" => key, "env" => "sandbox"})
      {:ok, device} = People.push_to(device.id, address)
      {:ok, device: device, key: key, says: says}
    end

    defp question(text),
      do: %Alert{
        kind: "needs_answer",
        key: "k",
        title: "Docs",
        text: text,
        path: "/agents/x",
        agents: ["x"]
      }

    defp opened(box, key, id) do
      <<nonce::binary-12, rest::binary>> = Base.decode64!(box)
      size = byte_size(rest) - 16
      <<sealed::binary-size(^size), tag::binary-16>> = rest

      :crypto.crypto_one_time_aead(
        :aes_256_gcm,
        Base.decode64!(key),
        nonce,
        sealed,
        id,
        tag,
        false
      )
    end

    test "hears who asks, and not what is said", ctx do
      assert :ok = Push.deliver([{:send, "n1", question("Drop the table?"), [ctx.ana.id]}])
      assert_receive {:sender, "/push", [signature], body}
      refute body =~ "table"
      refute body =~ "Docs"

      %{
        "key" => spki,
        "send" => [%{"to" => @token, "env" => "sandbox", "id" => "n1", "box" => box}]
      } = Jason.decode!(body)

      spki = Base.decode64!(spki)
      assert "sha256//" <> Base.encode64(:crypto.hash(:sha256, spki)) == ServerKey.pin()
      public = :public_key.pem_entry_decode({:SubjectPublicKeyInfo, spki, :not_encrypted})
      assert :public_key.verify(body, :sha256, Base.decode64!(signature), public)

      assert %{"title" => "Docs", "body" => "Drop the table?", "path" => "/agents/x"} =
               box |> opened(ctx.key, "n1") |> Jason.decode!()

      # Not as another alert's.
      assert opened(box, ctx.key, "n2") == :error
    end

    test "its length says little, and a long question is cut to what Apple takes", ctx do
      words = fn text -> %{title: "Docs", body: text, path: "/"} end

      assert byte_size(Push.seal(words.("Yes?"), ctx.key, "n")) ==
               byte_size(Push.seal(words.("Drop the table?"), ctx.key, "n"))

      long = Push.seal(words.(String.duplicate("é\n", 4_000)), ctx.key, "n")
      assert byte_size(long) < 3_000
      assert %{"body" => text} = long |> opened(ctx.key, "n") |> Jason.decode!()
      assert String.ends_with?(text, "…")
    end

    test "taken back with nothing in it; nobody with a phone is nothing to send", ctx do
      assert :ok = Push.deliver([{:withdraw, "n1", [ctx.ana.id]}])
      assert_receive {:sender, _, _, body}
      assert %{"send" => [%{"id" => "n1", "box" => nil}]} = Jason.decode!(body)
      assert :ok = Push.deliver([{:withdraw, "n1", [ctx.bo.id]}])
      refute_receive {:sender, _, _, _}, 200
    end

    test "a phone that takes none any more is forgotten", ctx do
      Agent.update(ctx.says, fn _ -> {200, %{"gone" => [@token]}} end)
      assert :ok = Push.deliver([{:withdraw, "n1", [ctx.ana.id]}])
      assert People.device(ctx.device.id).push == nil
    end

    test "not now is tried again; not covered is not", ctx do
      for {status, answer} <- [{503, :later}, {429, :later}, {402, :ok}] do
        Agent.update(ctx.says, fn _ -> {status, %{}} end)
        assert Push.deliver([{:withdraw, "n1", [ctx.ana.id]}]) == answer
      end
    end

    test "a phone signed in as someone else is theirs alone", ctx do
      {other, _} = People.add_device(ctx.bo, "LoopyardShell/1 iPhone", {127, 0, 0, 1})
      {:ok, _} = People.push_to(other.id, ctx.device.push)
      assert People.device(ctx.device.id).push == nil
      assert People.device(other.id).push["token"] == @token
    end

    test "an address is checked" do
      ok = %{"token" => @token, "key" => Base.encode64(<<0::256>>), "env" => "production"}
      assert {:ok, ^ok} = Push.address(Map.put(ok, "more", 1))

      for bad <- [%{"token" => "../x"}, %{"key" => "short"}, %{"env" => "x"}],
          do: assert(Push.address(Map.merge(ok, bad)) == :error)
    end
  end
end
