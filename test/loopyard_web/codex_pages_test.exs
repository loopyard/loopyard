defmodule LoopyardWeb.CodexPagesTest do
  # Codex on the pages: adding an account, and a machine's coding agents.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "a demo asks nobody for a real account or a Mac of their own", %{conn: conn} do
    var = "LOOPYARD_DEMO_LETS_ANYONE_IN"
    System.put_env(var, "every-visitor-is-an-owner")
    on_exit(fn -> System.delete_env(var) end)

    {:ok, new, _} = live(conn, ~p"/accounts/new")
    assert has_element?(new, "#demo-accounts", "made up")
    refute has_element?(new, "#providers")

    {:ok, machine, html} = live(conn, ~p"/machines/new")
    assert has_element?(machine, "#demo-machines", "made-up Mac")
    refute html =~ "curl"

    for path <- ~w(claude codex gemini gemini/key),
        do:
          assert(
            {:error, {:redirect, %{to: "/accounts/new"}}} = live(conn, "/accounts/new/" <> path)
          )
  end

  # The app is in Apple's App Store, whose rules keep an app from leading
  # people to pay anywhere else. What an account uses is said, not sold.
  test "no page for adding an account talks of paying", %{conn: conn} do
    for path <- ["", "/claude", "/codex", "/gemini", "/gemini/key"] do
      {:ok, _, html} = live(conn, "/accounts/new" <> path)
      refute html =~ ~r/\b(bills|billed|billing|pay for|rather pay|upgrade|buy)\b/i, path
    end
  end

  test "adding an account starts with whose it is, and Codex's page takes an API key", %{
    conn: conn
  } do
    {:ok, new, html} = live(conn, ~p"/accounts/new")
    assert has_element?(new, ~s|#providers a#provider-claude[href="/accounts/new/claude"]|)
    assert has_element?(new, ~s|#providers a#provider-codex[href="/accounts/new/codex"]|)
    assert html =~ "Anthropic" and html =~ "OpenAI"

    for {kind, icon} <- [{"claude", "bubble"}, {"codex", "brackets"}, {"gemini", "twins"}] do
      assert has_element?(new, ~s|#provider-#{kind} [data-provider-mark="#{icon}"] svg|)
    end

    # Our own drawings: a maker's logo is nowhere, not even as a file.
    refute has_element?(new, "#providers img")

    for logo <- ~w(claude openai gemini),
        do: refute(File.exists?("priv/static/icons/providers/#{logo}.svg"))

    {:ok, codex, html} = live(conn, ~p"/accounts/new/codex")
    # The steps, each named for where it happens.
    assert html =~ "Open OpenAI&#39;s sign-in page"
    assert html =~ "Enter this code there"
    assert html =~ "Settings → Security"
    assert html =~ "workspace admin"

    assert codex |> form("#codex-key", %{key: "not a key"}) |> render_submit() =~
             "not an OpenAI API key"

    key = "sk-proj-" <> String.duplicate("a", 40)
    codex |> form("#codex-key", %{key: key}) |> render_submit()
    account = Enum.find(Accounts.list(), &Accounts.codex?/1)
    assert account
    on_exit(fn -> Accounts.remove(account.id) end)
    # The key itself is never on a page.
    {:ok, inference, html} = live(conn, ~p"/inference")
    refute html =~ key

    # There is no estimate before the first turn.
    row = inference |> element("#account-#{account.id}") |> render()
    assert has_element?(inference, ~s|[data-provider="OpenAI"] #account-#{account.id}|)
    assert has_element?(inference, ~s|[data-provider="OpenAI"] h3|, "OpenAI")
    assert has_element?(inference, "#account-#{account.id} tbody td:first-of-type", "0")
    assert row =~ "No estimate"
    refute row =~ "$"
    assert row =~ "Read when an agent runs"

    # Its own page says it is Codex, and signs it in again with OpenAI's
    # steps, not Claude's.
    {:ok, page, html} = live(conn, ~p"/accounts/#{account.id}/settings")
    assert html =~ "Codex login"
    render_click(page, "edit", %{"row" => "sign_in"})
    assert has_element?(page, ~s|#codex-sign-in-again[href="/accounts/#{account.id}/codex"]|)

    {:ok, again, html} = live(conn, ~p"/accounts/#{account.id}/codex")
    assert html =~ "Sign in to #{account.name} again"
    assert html =~ "Enter this code there"
    assert html =~ "Settings → Security"
    refute has_element?(again, "#codex-key")
  end

  test "the account sheet moves a Claude agent to a ChatGPT sign-in", %{conn: conn} = ctx do
    auth = Jason.encode!(%{"tokens" => %{"refresh_token" => "test-refresh-token"}})
    {:ok, codex} = Accounts.add_codex("Codex", auth)
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    {:ok, sheet, _} = live(conn, "/agents/#{agent.id}/account")
    choice = ~s|[data-account-choice="#{codex.id}"]|
    refute sheet |> element(choice) |> render_click() =~ "no working sign-in"
    eventually(fn -> Agents.get(agent.id).account_id == codex.id end)
    eventually(fn -> has_element?(sheet, choice <> "[aria-checked=true]") end)
  end

  test "the picker and sheet agree across providers and recover from a stale tap",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    %{id: id} = agent(ctx)
    {:ok, sheet, _} = live(conn, "/agents/#{id}/model")
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    assert has_element?(sheet, "[aria-label='Claude model']", "Opus")
    old = Agents.summary(id).session.token
    assert :ok = Agents.move(id, codex.id)

    eventually(fn ->
      has_element?(chat, "#using-menu [aria-label='Codex model']", "GPT-6.3 Astra")
    end)

    eventually(fn -> has_element?(sheet, "[aria-label='Codex model']", "GPT-6.3 Astra") end)
    refute has_element?(sheet, "button", "Opus")
    assert has_element?(sheet, "[aria-label=Effort]", "Persistent")
    assert has_element?(chat, "#using-menu [aria-label=Effort]", "Persistent")
    render_click(sheet, "model", %{"generation" => old, "model" => "opus"})
    assert has_element?(sheet, "[role=alert]", "Choose again")
    current = Agents.summary(id).session.token
    assert {:error, _} = Agents.change_setting(id, current, :model, "opus")
    assert {:error, _} = Agents.change_setting(id, current, :effort, "unknown")
    assert Agents.get(id).effort == nil
    # The stale tap changed nothing: still Codex's first model, as the move set.
    assert Agents.get(id).model == "gpt-6.3-astra"
    sheet |> element("button", "GPT-6.3 Astra") |> render_click()
    refute has_element?(sheet, "[role=alert]")
    eventually(fn -> has_element?(chat, "#using-menu [aria-checked=true]", "GPT-6.3 Astra") end)
    choices = Loopyard.Inference.Session.available_models("codex", [%{value: "default"}])
    assert Enum.any?(choices, &(&1.value == "gpt-6.3-astra"))
    refute Enum.any?(choices, &(&1.value == "opus"))
  end

  test "Persistent agrees in chat, the model sheet and settings before launch and after a move",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    {:ok, sheet, _} = live(conn, "/agents/#{id}/model")
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    {:ok, settings, _} = live(conn, "/agents/#{id}/details?view=inference")
    sheet |> element("button", "GPT-6.3 Astra") |> render_click()
    request = %{"kind" => "do", "action" => "effort", "value" => "persistent"}

    assert {:ok, %{change: {:effort, "persistent"}}} =
             Loopyard.Actions.plan(Agents.get(id), request, [])

    sheet |> element("button", "Persistent") |> render_click()
    eventually(fn -> has_element?(chat, "#using-menu [aria-checked=true]", "Persistent") end)
    assert has_element?(sheet, "[aria-checked=true]", "Persistent")

    eventually(fn ->
      has_element?(settings, "#effort-side-pop [aria-checked=true]", "Persistent")
    end)

    assert Agents.get(id).effort == "persistent"
    stale = Agents.summary(id).session.token
    :ok = Agents.set_model(id, "gpt-6.2-sol")
    eventually(fn -> not has_element?(sheet, "button", "Persistent") end)
    assert Agents.get(id).effort == nil
    assert {:error, _} = Loopyard.Actions.plan(Agents.get(id), request, [])
    assert {:error, _} = Agents.change_setting(id, stale, :effort, "persistent")
    :ok = Agents.move(id, ctx.a.id)
    eventually(fn -> has_element?(sheet, "[aria-label='Claude model']") end)
    refute has_element?(chat, "#using-menu", "Persistent")
    refute has_element?(settings, "#effort-side-pop", "Persistent")
  end

  test "an agent can move to a Codex API key and back to Claude", ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    assert :ok = Agents.move(agent.id, codex.id)
    eventually(fn -> Agents.get(agent.id).account_id == codex.id end)
    assert :ok = Agents.move(agent.id, ctx.a.id)
    eventually(fn -> Agents.get(agent.id).account_id == ctx.a.id end)
  end

  test "a failed Codex start leaves the queued message retryable without Claude's wait",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "resets 3600")
    eventually(fn -> is_integer(Agents.summary(agent.id).status.resumes_in) end)
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")
    path = "/agents/#{agent.id}/account"
    assert has_element?(chat, ~s|[data-wait] a[href="#{path}"][data-shell="sheet"]|)
    {:ok, picker, _} = live(conn, path)
    assert has_element?(picker, ~s|#account-sheet[data-shell-present="sheet"]|)

    assert has_element?(
             picker,
             ~s|#account-sheet a[href="/agents/#{agent.id}"]:not([data-shell])|,
             "Back to conversation"
           )

    picker |> element(~s|[data-account-choice="#{codex.id}"]|) |> render_click()
    eventually(fn -> Agents.get(agent.id).account_id == codex.id and phase(agent.id) == :idle end)
    assert [%{status: :passed}] = items(agent.id, :wait)
    assert %{status: %{limited: nil, resumes_in: nil}, model_now: nil} = Agents.summary(agent.id)
    :ok = Agents.send_message(agent.id, "Still there?")
    eventually(fn -> phase(agent.id) == :idle end)
    {:ok, page, _} = live(conn, "/agents/#{agent.id}")
    # Red, with the way on; the message is still there to go with it.
    assert has_element?(page, "#trouble", "Couldn't start")
    assert has_element?(page, "#try-again", "Try again")
    assert has_element?(page, "#queue", "Still there?")
    assert has_element?(page, "#using-menu", "GPT-6.3 Astra")
    refute has_element?(page, "#using-menu", "Opus")
    before = Agents.get(agent.id).incarnation
    page |> element("#try-again") |> render_click()
    eventually(fn -> Agents.get(agent.id).incarnation == before + 1 end)
    assert Agents.summary(agent.id).status.queued == 1
  end

  test "an agent attachment survives reload and downloads only under that agent",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    other = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end)
    proc = Agents.proc_id(Agents.get(agent.id))
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")
    bytes = "a,b\n1,2"

    request = %{
      "kind" => "attachment",
      "name" => "Data sheet.csv",
      "data" => Base.encode64(bytes)
    }

    Agents.from_runner(agent.machine_id, {:propose, proc, "test-file", request})
    sha = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
    path = "/agents/#{agent.id}/artifacts/#{sha}?name=Data+sheet.csv"
    eventually(fn -> has_element?(chat, ~s|a[href="#{path}"]|, "Data sheet.csv") end)
    {:ok, again, _} = live(conn, "/agents/#{agent.id}")
    assert has_element?(again, ~s|a[href="#{path}"]|)
    assert has_element?(again, ~s|a[download="Data sheet.csv"]|)
    assert has_element?(again, "[data-delivery=download] [data-file-type]", "csv")
    assert has_element?(again, "[data-delivery=download] a", "Download")
    pdf = %{request | "name" => "Report.pdf", "data" => Base.encode64("%PDF-1.4")}
    Agents.from_runner(agent.machine_id, {:propose, proc, "test-pdf", pdf})
    eventually(fn -> has_element?(again, ~s|a[download="Report.pdf"]|) end)
    assert has_element?(again, "[data-delivery=preview] a", "Preview")
    assert has_element?(again, ~s|a:not([target]):not([download])|, "Report.pdf")

    # Pictures are drawn as pictures, together, and one given twice once.
    png = fn n ->
      <<137, "PNG\r\n", 26, 10, 13::32, "IHDR", n::32, 20::32, 8, 6, 0, 0, 0, 0::32>>
    end

    for {ref, n} <- [{"p1", 10}, {"p2", 11}, {"p3", 10}] do
      picture = %{request | "name" => ref <> ".png", "data" => Base.encode64(png.(n))}
      Agents.from_runner(agent.machine_id, {:propose, proc, ref, picture})
    end

    eventually(fn -> has_element?(again, ~s|[data-pictures="2"]|) end)
    refute render(again) =~ "p1.png"
    assert render(again) =~ "Attached 3 pictures"
    {:ok, reloaded, _} = live(conn, "/agents/#{agent.id}")
    assert has_element?(reloaded, ~s|[data-pictures="2"]|)
    response = get(conn, path)
    assert response.resp_body == bytes
    assert [disposition] = Plug.Conn.get_resp_header(response, "content-disposition")
    assert disposition =~ "attachment"
    assert disposition =~ "Data%20sheet.csv"
    assert get(conn, "/agents/#{other.id}/artifacts/#{sha}").status == 404
    refute Jason.encode!(Loopyard.Agents.Log.read(agent.id)) =~ Base.encode64(bytes)
  end

  test "only the current process can report losing the approval helper", %{conn: conn} = ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end)
    proc = Agents.proc_id(Agents.get(agent.id))
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")

    report = fn id, value ->
      Loopyard.Vitals.record(agent.machine_id, %{
        "procs" => [%{"id" => id, "exited" => false, "tools_connected" => value}]
      })
    end

    warnings = fn -> length(Regex.scan(~r/lost its Loopyard tools/, render(chat))) end
    report.(agent.id <> ".0", false)
    report.(proc, true)
    report.(proc, false)
    report.(proc, false)
    eventually(fn -> warnings.() == 1 end)
    report.(proc, true)
    report.(proc, false)
    eventually(fn -> warnings.() == 2 end)
  end

  def capture_health(_name, %{count: 1}, metadata, pid), do: send(pid, {:health, metadata})

  test "a tool outage warns once until recovery and replay never raises a new alarm",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_tools")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    event = [:loopyard, :inference, :integration]
    :ok = :telemetry.attach(id, event, &__MODULE__.capture_health/4, self())
    on_exit(fn -> :telemetry.detach(id) end)

    {:ok, chat, _} = live(conn, "/agents/#{id}")
    :ok = Agents.send_message(id, "test tools")

    for status <- [:failed, :recovered, :failed] do
      assert_receive {:health, %{agent_id: ^id, provider: "codex", status: ^status}}, 5000
    end

    warnings = fn view -> length(Regex.scan(~r/Approvals may be unavailable/, render(view))) end
    eventually(fn -> warnings.(chat) == 2 end)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
    Process.exit(pid, :kill)

    eventually(fn ->
      match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, id))
    end)

    {:ok, again, _} = live(conn, "/agents/#{id}")
    assert warnings.(again) == 2
    refute_receive {:health, %{agent_id: ^id}}
  end

  @tag :tmp_dir
  test "missing screenshot warns in chat even when the next generated image succeeds",
       %{conn: conn, tmp_dir: dir} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)

    File.cp!(
      Path.expand("../../packages/brand/priv/icons/ios/AppIcon-1024.png", __DIR__),
      Path.join(dir, "generated.png")
    )

    install_bridge(ctx, "fake_codex_image")
    agent = agent(ctx, %{"folder" => dir, "account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")
    :ok = Agents.send_message(agent.id, "Show the screenshot and generated picture")
    eventually(fn -> has_element?(chat, "[data-pictures] img") end)
    assert render(chat) =~ "An image did not reach chat"
  end

  @tag :tmp_dir
  test "Codex viewed and generated images reach chat as agent-scoped artifacts",
       %{conn: conn, tmp_dir: dir} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)

    bytes =
      File.read!(Path.expand("../../packages/brand/priv/icons/ios/AppIcon-1024.png", __DIR__))

    File.write!(Path.join(dir, "shot.png"), bytes)

    generated =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
      )

    File.write!(Path.join(dir, "generated.png"), generated)
    install_bridge(ctx, "fake_codex_image")
    agent = agent(ctx, %{"folder" => dir, "account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")
    :ok = Agents.send_message(agent.id, "Show me the screenshot")
    original = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
    url = "/agents/#{agent.id}/artifacts/#{original}"
    eventually(fn -> has_element?(chat, ~s|[data-pictures] img[src="#{url}?w=480"]|) end)

    assert get(conn, url).resp_body == bytes

    assert has_element?(
             chat,
             ~s|[data-pictures] img[loading="lazy"][decoding="async"][srcset*="?w=480 480w"]|
           )

    refute render(chat) =~ "data:image/"

    if Hyperkit.Images.driver() do
      for width <- [160, 320, 480, 640, 960] do
        response = get(conn, "#{url}?w=#{width}")
        assert response.status == 200
        assert Loopyard.Artifacts.size(response.resp_body) == {width, width}

        assert Plug.Conn.get_resp_header(response, "cache-control") == [
                 "private, max-age=31536000, immutable"
               ]
      end
    end

    sha = Base.encode16(:crypto.hash(:sha256, generated), case: :lower)
    path = "/agents/#{agent.id}/artifacts/#{sha}"
    eventually(fn -> has_element?(chat, ~s|[data-pictures] img[src^="#{path}"]|) end)
    assert get(conn, path).resp_body == generated
    refute Jason.encode!(Loopyard.Agents.Log.read(agent.id)) =~ "iVBORw0KGgo"
  end

  test "a ready Codex harness can restart without submitting another prompt",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_pricing")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    :ok = Agents.send_message(id, "Work")
    eventually(fn -> phase(id) == :ready end)
    before = Agents.get(id)
    assert before.session_id
    {:ok, settings, _} = live(conn, ~p"/agents/#{id}/details?view=machine")
    settings |> element("#agent-restart") |> render_click()

    eventually(fn ->
      Agents.get(id).incarnation == before.incarnation + 1 and phase(id) == :ready
    end)

    assert Agents.get(id).session_id == before.session_id
    assert [%{tokens: 610_000}] = Agents.summary(id).spent
  end

  test "Codex usage flows through ACP to Inference and the account", %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_pricing")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    :ok = Agents.send_message(id, "Work")
    eventually(fn -> Agents.summary(id).spent != [] end)
    assert [%{price: :estimated, tokens: 610_000, usd: 1.4}] = Agents.summary(id).spent

    {:ok, inference, _} = live(conn, ~p"/inference")

    assert has_element?(inference, ~s|#accounts-week [data-week-metric="Tokens"]|, "610k")

    assert has_element?(
             inference,
             ~s|#accounts-week [data-week-metric="Est. API cost"]|,
             "≈$1.40"
           )

    assert has_element?(inference, "#account-#{codex.id} summary", "610k")
    assert has_element?(inference, "#account-#{codex.id} summary", "≈$1.40")

    for period <- [1, 2] do
      row = "#account-#{codex.id} tbody tr:nth-child(#{period})"
      assert has_element?(inference, row <> " td:first-of-type", "610k")
      assert has_element?(inference, row <> " td:last-child", "≈$1.40")
    end

    {:ok, page, _} = live(conn, ~p"/accounts/#{codex.id}")
    assert has_element?(page, "#account-figures", "610k tokens")
    assert has_element?(page, "#account-figures", "≈$1.40")
    {:ok, _, settings} = live(conn, ~p"/agents/#{id}/details?view=inference")
    assert settings =~ "≈$1.40"
  end

  test "Codex expires unanswered approvals and rejects stale requests before auto approval",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_steering")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    :ok = Agents.send_message(id, "First")
    eventually(fn -> render(chat) =~ "Working on the first prompt" end)

    proc = Agents.proc_id(Agents.get(id))

    propose = fn ref, request ->
      Agents.from_runner(ctx.machine.id, {:propose, proc, ref, request})
    end

    confirm = %{"kind" => "confirm", "what" => "Deploy the build"}
    # Four and a half seconds left: long enough to be seen on a busy machine.
    propose.("short", Map.put(confirm, "approval_started_at", Loopyard.now() - 1_735_500))
    eventually(fn -> has_element?(chat, "#proposal-short", "Expires") end)
    [%{generation: generation}] = Agents.summary(id).proposals
    propose.("next", confirm)
    eventually(fn -> has_element?(chat, "#proposal-next") end, "the next", 600)
    assert {:error, _} = Agents.decide(id, "short", true, nil, generation)
    assert [%{ref: "next", generation: next}] = Agents.summary(id).proposals
    assert :ok = Agents.decide(id, "next", true, nil, next)
    :ok = Agents.set_auto_approve(id, true)

    propose.("stale", %{
      "approval_started_at" => Loopyard.now() - 1_800_000,
      "kind" => "do",
      "action" => "rename",
      "value" => "Too late"
    })

    # Each is kept as the decision it was, with what was asked, and is no error.
    expired = ~s([data-decision="expired"])
    eventually(fn -> has_element?(chat, expired, "Rename this agent") end, "the stale one")
    assert has_element?(chat, expired, "Deploy the build")
    assert has_element?(chat, expired, "Nothing was approved")
    refute render(chat) =~ "Approval expired"
    refute Agents.get(id).name == "Too late"
    assert [] = Agents.summary(id).proposals
  end

  test "a negotiated steer reaches a live Codex turn and a racing refusal falls back once",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_steering")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    :ok = Agents.send_message(id, "First")
    eventually(fn -> render(chat) =~ "Working on the first prompt" end)
    assert %{steering: true, since: since} = Agents.summary(id).status

    chat
    |> form("#composer", %{text: "Change direction"})
    |> render_submit(%{"stamp" => "steer-test"})

    eventually(fn -> has_element?(chat, "#queue", "Sending to current turn") end)
    refute has_element?(chat, "#queue button[phx-click=unsend]")
    refute has_element?(chat, "#queue button[phx-click=send_now]")
    :ok = Agents.send_message(id, "Keep the tests")
    eventually(fn -> render(chat) =~ "Direction changed" end)
    assert %{phase: :working, since: ^since, queued: 0} = Agents.summary(id).status

    eventually(fn ->
      has_element?(
        chat,
        "#items [data-turn-card=sent][data-turn-stamp=steer-test]",
        "Change direction"
      ) and
        not has_element?(chat, "#queue [data-turn-card=queued]")
    end)

    :ok = Agents.send_message(id, "One more thing")
    eventually(fn -> phase(id) == :ready and render(chat) =~ "Fallback delivered" end)

    assert ["First", "Change direction", "Keep the tests", "One more thing"] ==
             Enum.map(items(id, :user), & &1.text)

    assert Enum.all?(items(id, :user), &(not &1.waiting))

    assert [
             "Working on the first prompt",
             "I’ll keep the tests.",
             "Direction changed",
             "Fallback delivered"
           ] == said(id)

    {:ok, reloaded, _} = live(conn, ~p"/agents/#{id}")
    assert render(reloaded) =~ "I’ll keep the tests."
    refute render(reloaded) =~ "tests.Direction changed"

    assert [%{"of" => [_]}, %{"of" => [_]}] =
             Enum.filter(Loopyard.Agents.Log.read(id), &(&1["k"] == "sent"))
  end

  test "a queued paste stays compact through delivery, with the original available on demand",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_queue")
    agent = agent(ctx, %{"account_id" => codex.id})
    {:ok, view, _} = live(conn, "/agents/#{agent.id}")
    :ok = Agents.send_message(agent.id, "Work")
    eventually(fn -> render(view) =~ "First prompt running" end)
    refute has_element?(view, "#items [data-turn-excerpt]")

    report = Enum.map_join(1..1_000, "\n", &"Frame <#{&1}> on main thread")
    # The scripted agent only acknowledges a follow-up containing the last line.
    report = report <> " Check status"
    view |> form("#composer", %{text: report}) |> render_submit(%{"stamp" => "report"})

    eventually(fn ->
      has_element?(
        view,
        ~s|#queue summary[aria-label="Show all 1,000 lines"] span[aria-hidden=true]|,
        "Show all 1,000 lines"
      )
    end)

    assert has_element?(view, "#queue [data-send-text]", "Frame <6>")
    refute has_element?(view, "#queue", "Frame <7>")
    assert has_element?(view, "#queue button[phx-click=unsend]")
    [_, %{n: n, text: ^report, waiting: true}] = items(agent.id, :user)
    path = "/agents/#{agent.id}/items/u-#{n}"
    assert has_element?(view, ~s|#queue a[href="#{path}"]|, "Show all 1,000 lines")
    assert has_element?(view, ~s|#queue details[data-turn-raw="#{path}/raw"]|)
    assert response(get(conn, path <> "/raw"), 200) == report

    # Removing another paste closes access to that text and leaves this one alone.
    view |> form("#composer", %{text: report}) |> render_submit(%{"stamp" => "duplicate"})
    remove = "#queue [data-turn-stamp=duplicate] button[phx-click=unsend]"
    eventually(fn -> has_element?(view, remove) end)
    %{n: duplicate} = List.last(items(agent.id, :user))
    view |> element(remove) |> render_click()
    assert response(get(conn, "/agents/#{agent.id}/items/u-#{duplicate}/raw"), 404)

    view |> element("#queue button[phx-click=stop_and_send]") |> render_click()
    eventually(fn -> has_element?(view, "#items summary", "Show all 1,000 lines") end)
    eventually(fn -> render(view) =~ "Status delivered" end)
    refute has_element?(view, "#queue [data-turn-excerpt]")
    refute has_element?(view, "#items [data-kind=user]", "Frame <7>")
    assert response(get(conn, path <> "/raw"), 200) == report
    {:ok, message, _} = live(conn, path)
    assert has_element?(message, "p", "Frame <1000>")
    refute has_element?(message, "[data-turn-excerpt]")
  end

  test "a queued follow-up can stop its own turn and is delivered once after cancellation",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_queue")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    :ok = Agents.send_message(id, "Work")
    eventually(fn -> render(chat) =~ "First prompt running" end)

    chat
    |> form("#composer", %{text: "Check status"})
    |> render_submit(%{"stamp" => "queue-test"})

    eventually(fn ->
      has_element?(chat, "#queue", "Check status") and
        has_element?(chat, "#queue button[phx-click=stop_and_send]", "Stop and send")
    end)

    assert has_element?(chat, "header #using")
    refute has_element?(chat, "#composer #using")

    assert has_element?(
             chat,
             "#queue [data-turn-card=queued][data-turn-stamp=queue-test]",
             "Queued until this turn ends"
           )

    assert has_element?(chat, "#queue [data-turn-card=queued] button[phx-click=unsend]")
    [%{n: n}] = Enum.filter(items(id, :user), & &1[:waiting])
    since = Agents.summary(id).status.since
    assert {:error, _} = Agents.stop_and_send(id, n, since - 1)
    chat |> element("#queue button[phx-click=stop_and_send]") |> render_click()
    eventually(fn -> phase(id) == :ready and render(chat) =~ "Status delivered" end)

    eventually(fn ->
      has_element?(
        chat,
        "#items [data-turn-card=sent][data-turn-stamp=queue-test]",
        "Check status"
      )
    end)

    refute has_element?(chat, "#queue [data-turn-stamp=queue-test]")
    assert {:error, _} = Agents.stop_and_send(id, n, since)
    assert [%{text: "Work"}, %{text: "Check status", waiting: false}] = items(id, :user)
    assert Agents.summary(id).status.queued == 0
  end

  test "two chats, task and model sheet survive a child approval and a crash during handoff",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_child")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    {:ok, second, _} = live(conn, "/agents/#{id}")
    {:ok, sheet, _} = live(conn, "/agents/#{id}/model")
    :ok = Agents.send_message(id, "Review")
    eventually(fn -> Agents.summary(id).status.waiting end)
    [%{request_id: rid, parent: key}] = items(id, :permission)
    assert is_binary(key)
    {:ok, task, _} = live(conn, "/agents/#{id}/tasks/#{key}")

    eventually(fn ->
      render(task) =~ "Review release" and render(task) =~ "Checking the patch"
    end)

    eventually(fn -> render(chat) =~ "Run tests" and render(second) =~ "Run tests" end)
    assert render(chat) =~ "Codex wants to use"
    refute render(chat) =~ "Checking the patch"
    refute render(second) =~ "Checking the patch"
    refute render(task) =~ "Claude wants to use"
    assert has_element?(task, "a[href='/agents/#{id}?at=ask-#{rid}']", "Answer in chat")
    eventually(fn -> render(sheet) =~ "Test Model" end)
    refute render(sheet) =~ "Extra high"
    old = Agents.summary(id).session
    refute has_element?(sheet, "button", "Persistent")
    assert old.efforts == ["low", "high"]
    :ok = Agents.send_message(id, "Follow up")
    eventually(fn -> Agents.summary(id).status.queued == 1 end)
    refute has_element?(chat, "#queue button[phx-click=send_now]")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
    Process.exit(pid, :kill)

    eventually(fn ->
      match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, id))
    end)

    assert Agents.summary(id).session == old
    assert [%{request_id: ^rid, status: :open}] = items(id, :permission)
    assert [%{text: "Checking the patch"} | _] = Agents.task(id, key).items
    assert Agents.summary(id).status.queued == 1
    assert {:error, _} = Agents.change_setting(id, old.token, :effort, "max")
    :ok = Agents.move(id, ctx.a.id, :drain)
    eventually(fn -> Agents.get(id).account_id == ctx.a.id and phase(id) == :ready end)
    assert Agents.get(id).incarnation == 2
    assert {:error, _} = Agents.answer(id, rid, :allow)
    assert {:error, _} = Agents.change_setting(id, old.token, :model, "test-model")
    assert [%{status: :cancelled}] = items(id, :permission)
    assert Agents.task(id, key).head.task.status == "stopped"
    eventually(fn -> render(task) =~ "Stopped" end)
    refute has_element?(task, "[phx-click=stop_task]")
    assert {:error, _} = Agents.stop_task(id, key, old.token)
    eventually(fn -> render(sheet) =~ "Extra high" and not (render(sheet) =~ "Test Model") end)

    for client <- [chat, second] do
      eventually(fn -> not has_element?(client, "[phx-value-id='#{rid}']") end)
      assert render(client) =~ "Review release"
    end

    assert [%{text: "Review"}, %{text: "Follow up", waiting: false}] = items(id, :user)
  end

  test "the task page stops only its advertised child and releases its permission",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_child")
    %{id: id} = agent(ctx, %{"account_id" => codex.id})
    :ok = Agents.send_message(id, "Review")
    eventually(fn -> Agents.summary(id).status.waiting end)
    [%{parent: key}] = items(id, :permission)
    {:ok, task, _} = live(conn, "/agents/#{id}/tasks/#{key}")
    eventually(fn -> has_element?(task, "[phx-click=stop_task]") end)
    {:ok, token} = Agents.watch_link(id)
    {:ok, viewer, _} = live(conn, "/watch/#{token}/tasks/#{key}")
    assert render(viewer) =~ "Run tests"
    refute has_element?(viewer, "#stop-task")
    refute render(viewer) =~ "Answer in chat"
    task |> element("[phx-click=stop_task]") |> render_click()
    eventually(fn -> render(viewer) =~ "Stopped" end)
    eventually(fn -> render(task) =~ "Stopped" end)
    refute has_element?(task, "[phx-click=stop_task]")
    assert %{phase: :working, waiting: false, agents: 0} = Agents.summary(id).status
    assert [%{status: :cancelled}] = items(id, :permission)
  end

  defp live_session(ctx) do
    {:ok, account} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(account.id) end)
    install_bridge(ctx, "fake_codex_session")
    %{id: id} = agent(ctx, %{"account_id" => account.id})
    :ok = Agents.send_message(id, "hello")

    eventually(
      fn -> Agents.summary(id).session.ready and "Ready to help." in said(id) end,
      "ACP session ready",
      800
    )

    id
  end

  test "the model sheet, chat menu and settings follow the same live options across a move",
       ctx do
    id = live_session(ctx)
    {:ok, settings, _} = live(ctx.conn, "/agents/#{id}/details?view=machine")
    {:ok, column, _} = live(ctx.conn, "/agents/#{id}/details?view=inference")
    {:ok, chat, _} = live(ctx.conn, "/agents/#{id}")
    {:ok, sheet, _} = live(ctx.conn, "/agents/#{id}/model")
    assert has_element?(settings, "#agent-process", "Codex 2.16.1")
    assert Agents.summary(id).session.command_count == 7
    assert has_element?(chat, "#using-menu-controls", "Collaboration")

    assert has_element?(
             chat,
             ~s|#using-menu [aria-label="Codex model"] [aria-checked=true]|,
             "Astra"
           )

    assert has_element?(sheet, ~s|[aria-label="Codex model"] [aria-checked=true]|, "Astra")
    assert has_element?(sheet, "#model-sheet-controls", "Permissions")
    refute has_element?(chat, "#using-menu-controls [phx-value-choice]")
    generation = Agents.summary(id).session.token
    assert {:error, _} = Agents.change_control(id, generation, "mode", "forged")

    sheet |> element("#model-sheet-controls [phx-value-key=collaboration_mode]") |> render_click()
    sheet |> element("#model-sheet-controls [phx-value-choice=plan]") |> render_click()
    eventually(fn -> has_element?(chat, "#using-menu-controls", "Plan") end)
    eventually(fn -> has_element?(column, "#session-side", "Plan") end)
    assert {:error, _} = Agents.change_control(id, generation, "mode", "read-only")

    assert has_element?(column, "[phx-value-choice=fast][data-confirm]")
    column |> element("#session-side [phx-value-choice=fast]") |> render_click()
    eventually(fn -> has_element?(chat, "#conversation", "declined the setting") end)
    assert has_element?(column, "#session-side", "Standard")
    refute render(chat) =~ "Private error"
    current = Agents.summary(id).session.token
    :ok = Agents.move(id, ctx.a.id)
    eventually(fn -> Agents.get(id).account_id == ctx.a.id end)
    eventually(fn -> not has_element?(chat, "#using-menu-controls") end)
    refute has_element?(sheet, "#model-sheet-controls")
    assert {:error, _} = Agents.change_control(id, current, "mode", "agent-full-access")
    assert {:error, _} = Agents.send_command(id, current, "/status", "person", "old")
    refute has_element?(settings, "#agent-process", "Codex")
  end

  test "the app's bar names the model in use at each stage of a move to another provider", ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    install_bridge(ctx, "fake_codex_session")
    %{id: id} = agent(ctx, %{"model" => "opus"})

    app =
      Plug.Conn.put_req_header(
        ctx.conn,
        "user-agent",
        "Mozilla/5.0 (Macintosh) LoopyardShell/185"
      )

    {:ok, chat, _} = live(app, "/agents/#{id}")

    named = fn ->
      chat
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s|[data-shell-item="inspector"][data-shell-pane$="view=inference"]|)
      |> LazyHTML.attribute("data-shell-label")
      |> hd()
    end

    :ok = Agents.send_message(id, "slow work")
    eventually(fn -> phase(id) == :working end)
    assert named.() =~ "Opus"

    # Its note is written by the model it leaves, which is still named.
    :ok = Agents.move(id, codex.id, :drain)
    summary = Agents.summary(id)
    if summary.agent.account_id == ctx.a.id, do: assert(named.() =~ "Opus")

    # From the moment the other account has it, the model that starts there.
    eventually(fn -> Agents.get(id).account_id == codex.id end)
    eventually(fn -> not (named.() =~ "Opus") end)
    refute named.() == "Model"
    eventually(fn -> is_nil(Agents.summary(id).status.moving) end, "moved", 800)
    assert named.() =~ "Astra"
  end

  test "a chosen command goes once and cannot be sent after the catalog is withdrawn", ctx do
    id = live_session(ctx)
    {:ok, chat, _} = live(ctx.conn, "/agents/#{id}")
    token = Agents.summary(id).session.token
    assert has_element?(chat, ~s|#composer[data-command-token="#{token}"]|)
    assert [%{name: "$find-skills"}] = Agents.commands(id, token, "$find")

    assert [%{name: "/review", hint: "optional review instructions"}] =
             Agents.commands(id, token, "/rev")

    first = Agents.commands(id, token, "/")
    assert length(first) == 6
    assert %{page: 1, pages: pages, matches: rest} = Agents.command_page(id, token, "/", 1)
    assert pages >= 2 and rest != []
    refute Enum.any?(rest, &(&1 in first))

    for _ <- 1..2 do
      chat
      |> form("#composer", %{"text" => "/status"})
      |> render_submit(%{"command" => token, "stamp" => "once"})
    end

    eventually(fn -> "Session status" in said(id) and phase(id) == :ready end)
    assert Enum.count(items(id, :user), &(&1.text == "/status")) == 1
    assert :ok = Agents.send_command(id, token, "/review changes", nil, "another")
    eventually(fn -> "Review requested" in said(id) and phase(id) == :ready end)
    :ok = Agents.send_message(id, "remove commands")
    eventually(fn -> not has_element?(chat, "#composer[data-command-token]") end)
    assert Agents.commands(id, token, "/") == []
    assert {:error, _} = Agents.send_command(id, token, "/status", nil, "nope")

    chat
    |> form("#composer", %{"text" => "/status"})
    |> render_submit(%{"command" => token, "stamp" => "late"})

    assert_push_event(chat, "command_refused", %{})
    assert Enum.count(items(id, :user), &(&1.text == "/status")) == 1
  end

  test "a Codex tool approval shows the actual MCP request and only grants one use", ctx do
    id = live_session(ctx)
    {:ok, chat, _} = live(ctx.conn, "/agents/#{id}")
    :ok = Agents.send_message(id, "check MCP permission")
    eventually(fn -> items(id, :permission) != [] end)
    assert [%{status: :open, tool: "loopyard: confirm", request_id: rid}] = items(id, :permission)
    # The log can lead the LiveView patch. Wait for this request's card
    # and exercise the same one-time decision as the person in chat.
    allow = ~s(#items button[phx-value-answer=allow][phx-value-id="#{rid}"])
    eventually(fn -> has_element?(chat, allow) end, "Codex permission in the chat")
    assert has_element?(chat, "#items", "wants to use loopyard: confirm")
    assert has_element?(chat, "#items", "Synthetic receipt check")
    refute has_element?(chat, "#items", "wants to use Bash")
    chat |> element(allow) |> render_click()
    eventually(fn -> "Permitted once" in said(id) and phase(id) == :ready end)
    eventually(fn -> not has_element?(chat, allow) end, "removal of the answered request")
    assert {:error, _} = Agents.answer(id, rid, :allow)
  end

  test "read-only asks for permission and a pending approval blocks mode changes", ctx do
    id = live_session(ctx)
    :ok = Agents.change_control(id, Agents.summary(id).session.token, "mode", "read-only")

    eventually(fn ->
      Enum.any?(Agents.summary(id).session.controls, &(&1.value == "read-only"))
    end)

    :ok = Agents.send_message(id, "supervised command")
    eventually(fn -> items(id, :permission) != [] end)
    assert [%{status: :open, tool: "Bash", request_id: request}] = items(id, :permission)

    assert {:error, _} =
             Agents.change_control(id, Agents.summary(id).session.token, "mode", "agent")

    :ok = Agents.answer(id, request, :deny)
    eventually(fn -> "Command declined" in said(id) and phase(id) == :ready end)
    :ok = Agents.change_control(id, Agents.summary(id).session.token, "mode", "agent")
    eventually(fn -> Enum.any?(Agents.summary(id).session.controls, &(&1.value == "agent")) end)
    :ok = Agents.send_message(id, "supervised command")
    eventually(fn -> "No request" in said(id) end)
    assert [%{status: :denied}] = items(id, :permission)
  end

  test "a declined Codex step leaves a connected helper available until a real loss", ctx do
    id = live_session(ctx)
    agent = Agents.get(id)
    proc = Agents.proc_id(agent)
    Agents.tools_status(agent.machine_id, proc, true)
    {:ok, settings, _} = live(ctx.conn, "/agents/#{id}/details?view=machine")
    {:ok, chat, _} = live(ctx.conn, "/agents/#{id}")
    eventually(fn -> has_element?(settings, "#agent-process", "Connected") end)

    :ok = Agents.send_message(id, "empty tool failure")
    eventually(fn -> "The request was declined." in said(id) and phase(id) == :ready end)
    assert [%{status: :error, output: ""}] = items(id, :tool)
    refute render(chat) =~ "Approvals may be unavailable"
    assert has_element?(settings, "#agent-process", "Connected")
    refute render(settings) =~ "Reconnect tools"

    Agents.tools_status(agent.machine_id, proc, false)
    eventually(fn -> has_element?(settings, "#agent-process", "Disconnected") end)
    assert render(settings) =~ "Reconnect tools"
    eventually(fn -> render(chat) =~ "lost its Loopyard tools" end)
  end

  test "a delayed setting warns once, remains unconfirmed and accepts a late refusal", ctx do
    id = live_session(ctx)
    {:ok, settings, _} = live(ctx.conn, "/agents/#{id}/details?view=machine")
    {:ok, sheet, _} = live(ctx.conn, "/agents/#{id}/model")

    :ok =
      :telemetry.attach(
        id,
        [:loopyard, :inference, :timeout],
        &__MODULE__.capture_health/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(id) end)
    :ok = Agents.change_control(id, Agents.summary(id).session.token, "mode", "agent-full-access")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
    %{proc: proc, requests: requests} = :sys.get_state(pid)
    [rid] = for {rid, {:control, "mode", _}} <- requests, do: rid
    send(pid, {:protocol_timeout, "retired", rid})
    refute Agents.summary(id).session.diagnostics.delayed
    assert Agents.summary(id).session.pending == "mode"
    for _ <- 1..2, do: send(pid, {:protocol_timeout, proc, rid})
    assert_receive {:health, %{agent_id: ^id, provider: "codex"}}, 2000
    eventually(fn -> has_element?(settings, "#session-diagnostics", "Waiting for the agent") end)
    eventually(fn -> has_element?(sheet, "#model-sheet-controls", "Unconfirmed") end)
    refute Agents.summary(id).session.ready
    refute_received {:health, %{agent_id: ^id}}
    assert phase(id) == :ready

    # The transport returns after the warning. The request was never retried.
    reply =
      Jason.encode!(%{
        "type" => "control_response",
        "response" => %{"subtype" => "error", "request_id" => rid, "error" => "denied"}
      })

    Agents.from_runner(ctx.machine.id, {:output, proc, :sys.get_state(pid).seq + 1, reply})
    eventually(fn -> Agents.summary(id).session.ready end)
    send(pid, {:protocol_timeout, proc, rid})
    refute Agents.summary(id).session.diagnostics.delayed

    assert [%{value: "agent"}] =
             Enum.filter(Agents.summary(id).session.controls, &(&1.key == "mode"))

    eventually(fn -> has_element?(sheet, "#model-sheet-controls", "Auto review") end)
    refute_received {:health, %{agent_id: ^id}}
  end

  test "Codex reconnect is explicit, scoped to the advertised command and confirmed by tools",
       ctx do
    id = live_session(ctx)
    agent = Agents.get(id)
    proc = Agents.proc_id(agent)
    {:ok, page, _} = live(ctx.conn, "/agents/#{id}/details?view=machine")
    Agents.tools_status(agent.machine_id, proc, false)
    eventually(fn -> has_element?(page, "#reconnect-tools[data-confirm]") end)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
    send(pid, {:repair_tools, proc})
    assert Agents.summary(id).session.diagnostics.tools == :down
    page |> element("#reconnect-tools") |> render_click()
    eventually(fn -> "Reconnecting tools" in said(id) end)
    assert Agents.summary(id).session.diagnostics.tools == :repairing
    Agents.tools_status(agent.machine_id, proc, true)
    eventually(fn -> has_element?(page, "#agent-process", "Connected") end)
    refute has_element?(page, "#reconnect-tools")
    assert {:error, _} = Agents.reconnect_tools(id, Agents.summary(id).session.token)
  end

  test "Claude permissions, skills and targeted recovery use the same views", ctx do
    %{id: id} = agent(ctx)
    :ok = Agents.send_message(id, "show controls")
    eventually(fn -> phase(id) == :ready end)
    {:ok, settings, html} = live(ctx.conn, "/agents/#{id}/details?view=machine")
    {:ok, column, _} = live(ctx.conn, "/agents/#{id}/details?view=inference")
    assert html =~ "Claude Code 2.1.346"
    assert has_element?(column, "#session-side", "Default")
    session = Agents.summary(id).session
    assert [%{name: "/deploy-test"}] = Agents.commands(id, session.token, "/deploy")
    :ok = Agents.change_control(id, session.token, "permission", "plan")
    eventually(fn -> has_element?(column, "#session-side", "Plan") end)
    :ok = Agents.send_message(id, "risky delete")
    eventually(fn -> items(id, :permission) != [] end)
    assert [%{status: :open, request_id: request}] = items(id, :permission)
    agent = Agents.get(id)
    proc = Agents.proc_id(agent)
    Agents.tools_status(agent.machine_id, proc, false)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
    send(pid, {:repair_tools, proc <> ".old"})
    send(pid, {:repair_tools, proc})
    assert Agents.summary(id).session.diagnostics.tools == :down
    assert [%{status: :open}] = items(id, :permission)
    :ok = Agents.answer(id, request, :deny)
    eventually(fn -> phase(id) == :ready end)
    eventually(fn -> Agents.summary(id).session.diagnostics.tools == :repairing end)

    reconnects =
      for %{"k" => "in", "m" => %{"request" => %{"subtype" => "mcp_reconnect"} = req}} <-
            Loopyard.Agents.Log.read(id),
          do: req

    assert [%{"serverName" => "loopyard"}] = reconnects
    Agents.tools_status(agent.machine_id, proc, true)
    eventually(fn -> has_element?(settings, "#agent-process", "Connected") end)
  end

  test "one checklist for the turn survives refresh and another turn starts a new one", ctx do
    id = live_session(ctx)
    {:ok, chat, _} = live(ctx.conn, "/agents/#{id}")
    :ok = Agents.send_message(id, "plan steps")
    eventually(fn -> has_element?(chat, "[data-kind=plan]", "1 of 2 done") end)
    assert has_element?(chat, "[data-kind=plan] [aria-label=completed]")
    assert has_element?(chat, "[data-kind=plan] [aria-label=in_progress]")
    {:ok, again, _} = live(ctx.conn, "/agents/#{id}")
    assert has_element?(again, "[data-kind=plan]", "1 of 2 done")
    assert [%{steps: [{_, "completed"}, {_, "in_progress"}]}] = items(id, :plan)
    :ok = Agents.send_message(id, "plan steps")
    eventually(fn -> length(items(id, :plan)) == 2 end)
  end

  defp ask_message(sender, recipient, text, ref) do
    from = Agents.get(sender)

    request = %{
      "kind" => "message",
      "recipient" => recipient,
      "message" => text,
      "routine" => true,
      "source" => "forged"
    }

    Agents.from_runner(from.machine_id, {:propose, Agents.proc_id(from), ref, request})
    Agents.summary(sender).proposals
  end

  test "Claude and Codex messages require a preview and a decision in either direction", ctx do
    codex = live_session(ctx)
    %{id: claude} = agent(ctx, %{"name" => "Reviewer", "group" => "Tools"})
    :ok = Agents.send_message(claude, "hello")
    eventually(fn -> phase(claude) == :ready end)
    text = "/compact\nRead the patch & <check> before shipping."

    for {sender, recipient} <- [{codex, claude}, {claude, codex}] do
      ref = Loopyard.new_id()
      :ok = Agents.set_auto_approve(sender, true)
      assert Loopyard.Health.others(Agents.get(sender)) =~ "ID #{recipient}"
      {:ok, page, _} = live(ctx.conn, "/agents/#{sender}")
      {:ok, other, _} = live(ctx.conn, "/agents/#{recipient}")

      assert [%{routine: false, preview: ^text, generation: gen}] =
               ask_message(sender, recipient, text, ref)

      eventually(fn -> has_element?(page, "[data-message-preview]", "Read the patch") end)
      assert has_element?(page, "[data-decide]", recipient)
      refute Enum.any?(items(recipient, :user), &(&1.text == text))
      assert {:error, _} = Agents.decide(sender, ref, true, nil, "old")
      :ok = Agents.decide(sender, ref, true, nil, gen)
      eventually(fn -> Enum.any?(items(recipient, :user), &(&1.text == text)) end)

      eventually(fn ->
        has_element?(other, "[data-turn-card]", "Agent · " <> Agents.get(sender).name)
      end)

      assert [] = ask_message(sender, recipient, text, ref)

      assert [%{sender: %{"id" => ^sender}, by: nil}] =
               Enum.filter(items(recipient, :user), &(&1.text == text))

      assert Enum.any?(Loopyard.Agents.Log.read(recipient), fn
               %{
                 "sender" => %{"id" => ^sender},
                 "m" => %{
                   "message" => %{
                     "content" => [%{"text" => "[Message from Loopyard agent " <> _}]
                   }
                 }
               } ->
                 true

               _ ->
                 false
             end)

      eventually(fn -> phase(recipient) == :ready end)
    end
  end

  defp ask_with_files(sender, recipient, text, ref, files) do
    from = Agents.get(sender)

    attachments =
      for {name, bytes} <- files, do: %{"name" => name, "data" => Base.encode64(bytes)}

    request = %{
      "kind" => "message",
      "recipient" => recipient,
      "message" => text,
      "attachments" => attachments
    }

    Agents.from_runner(from.machine_id, {:propose, Agents.proc_id(from), ref, request})
    Agents.summary(sender).proposals
  end

  test "a peer message carries its files to either provider, shown before and after", ctx do
    codex = live_session(ctx)
    %{id: claude} = agent(ctx, %{"name" => "Reviewer"})
    :ok = Agents.send_message(claude, "hello")
    eventually(fn -> phase(claude) == :ready end)

    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
      )

    zip = <<80, 75, 3, 4, 0, 255>>
    files = [{"Screenshot 1.png", png}, {"notes.txt", "steps to see it"}, {"trace.zip", zip}]

    for {sender, recipient} <- [{claude, codex}, {codex, claude}] do
      ref = Loopyard.new_id()
      text = "Feedback for you, with the screenshot."
      {:ok, page, _} = live(ctx.conn, "/agents/#{sender}")
      {:ok, other, _} = live(ctx.conn, "/agents/#{recipient}")

      assert [%{attachments: attached, generation: gen}] =
               ask_with_files(sender, recipient, text, ref, files)

      assert [%{name: "Screenshot 1.png", sha: sha, type: "image/png"}, _, _] = attached

      # The person sees the picture and the files' names before deciding.
      eventually(fn -> has_element?(page, "[data-message-attachments] img") end)

      assert has_element?(
               page,
               ~s|[data-message-attachments] img[src^="/agents/#{sender}/artifacts/#{sha}"]|
             )

      assert has_element?(page, "[data-message-attachments]", "notes.txt")
      assert has_element?(page, "[data-message-attachments]", "trace.zip")
      assert get(ctx.conn, "/agents/#{sender}/artifacts/#{sha}").resp_body == png

      :ok = Agents.decide(sender, ref, true, nil, gen)

      card =
        eventually(fn ->
          Enum.find(items(recipient, :user), &(&1[:sender] && &1.text == text))
        end)

      # The recipient has its own copy of the picture, by hash, and the
      # file it cannot read inline in its own files folder, by name.
      assert [%{sha: own}] = card.images
      assert {:ok, _, "image/png"} = Loopyard.Artifacts.find(recipient, own)
      assert Enum.map(card.files, & &1.name) == ["notes.txt", "trace.zip"]

      eventually(fn ->
        has_element?(
          other,
          ~s|[data-turn-card] img[src^="/agents/#{recipient}/artifacts/#{own}"]|
        )
      end)

      assert has_element?(other, "[data-turn-card]", "Agent · " <> Agents.get(sender).name)
      folder = Loopyard.Uploads.dir(Agents.get(recipient))
      eventually(fn -> File.read(Path.join(folder, "trace.zip")) == {:ok, zip} end)

      [entry] =
        for %{"sender" => %{"id" => ^sender}, "peer_text" => ^text} = e <-
              Loopyard.Agents.Log.read(recipient),
            do: e

      content = entry["m"]["message"]["content"]
      assert [%{"type" => "text", "text" => "[Message from Loopyard agent " <> _} | _] = content
      assert Enum.any?(content, &match?(%{"type" => "image"}, &1))
      assert Enum.any?(content, &match?(%{"type" => "document", "title" => "notes.txt"}, &1))
      # The only path it is told is one in its own folder.
      note = List.last(content)["text"]
      assert note =~ Path.join(folder, "trace.zip")
      refute inspect(content) =~ "/agents/#{sender}/"
      eventually(fn -> phase(recipient) == :ready end)
    end
  end

  test "a peer message's files are refused past the limits, or as files nowhere to keep them",
       ctx do
    %{id: a} = agent(ctx, %{"name" => "Sender"})
    %{id: b} = agent(ctx, %{"name" => "Recipient"})
    :ok = Agents.send_message(a, "hello")
    eventually(fn -> phase(a) == :ready end)
    big = :binary.copy(<<0>>, 30_000_001)
    assert [] == ask_with_files(a, b, "too big", "big", [{"big.bin", big}])
    many = for i <- 1..11, do: {"n#{i}.txt", "x"}
    assert [] == ask_with_files(a, b, "too many", "many", many)
    assert [] == ask_with_files(a, b, "bad name", "name", [{"../x.txt", "x"}])
    assert [] == ask_with_files(a, b, "empty", "empty", [{"x.txt", ""}])

    # A machine that keeps no files takes pictures and text, not a zip.
    Machines.learned(ctx.machine.id, &Map.delete(&1, "files"))
    eventually(fn -> Loopyard.Uploads.dir(Agents.get(b)) == nil end)
    assert [] == ask_with_files(a, b, "a zip", "zip", [{"x.zip", <<80, 75, 3, 4, 0, 255>>}])

    assert [%{attachments: [%{name: "x.txt"}]}] =
             ask_with_files(a, b, "text", "text", [{"x.txt", "plain words"}])
  end

  test "a peer message approved once goes once: renamed, busy or not, never asked again",
       ctx do
    %{id: a} = agent(ctx, %{"name" => "Reviewer"})
    %{id: b} = agent(ctx, %{"name" => "Reviewer"})
    %{id: c} = agent(ctx, %{"name" => "Archived"})
    :ok = Agents.send_message(a, "hello")
    eventually(fn -> phase(a) == :ready end)
    assert [] == ask_message(a, a, "hello", "self")
    assert [] == ask_message(a, b, "", "empty")
    assert [] == ask_message(a, b, String.duplicate("a", 1201), "long")
    [%{generation: gen}] = ask_message(a, b, "no", "declined")
    :ok = Agents.decide(a, "declined", false, nil, gen)
    assert [] == ask_message(a, b, "no", "declined")

    # Renamed between the proposal and the approval: the same agent, so it
    # goes (it used to be refused, and the sender asked again).
    [%{generation: gen}] = ask_message(a, b, "renamed", "renamed")
    :ok = Agents.update(b, %{"name" => "Someone else"})
    :ok = Agents.decide(a, "renamed", true, nil, gen)
    eventually(fn -> Enum.any?(items(b, :user), &(&1.text == "renamed")) end)

    # Busy asking the person something: kept, and read once the turn is
    # over, not refused and not taken as the answer.
    :ok = Agents.send_message(b, "ask here")
    eventually(fn -> items(b, :question) != [] end)
    [%{generation: gen}] = ask_message(a, b, "not an answer", "busy")
    :ok = Agents.decide(a, "busy", true, nil, gen)

    eventually(fn ->
      Enum.any?(
        Loopyard.Agents.Log.read(a),
        &match?(%{"e" => "delivery", "ref" => "busy", "result" => "queued"}, &1)
      )
    end)

    assert [%{status: :open}] = items(b, :question)

    assert Enum.any?(
             Loopyard.Agents.Log.read(b),
             &match?(%{"peer_text" => "not an answer", "d" => false}, &1)
           )

    # Archived after the approval: refused, and the sender is told not to
    # propose it again.
    [%{generation: gen}] = ask_message(a, c, "gone soon", "archived")
    :ok = Agents.archive(c)
    :ok = Agents.decide(a, "archived", true, nil, gen)
    eventually(fn -> Enum.any?(items(a, :note), &(&1[:text] =~ "archived or is gone")) end)
    assert [] == ask_message(a, c, "gone", "archived again")
  end

  test "only the local packed server supplies a missing bridge" do
    alias Loopyard.LocalRunner
    exe = "/test/loopyard"
    facts = %{"home" => "/test"}
    supplied = LocalRunner.with_bridge("local", facts, exe)
    assert %{"command" => ^exe, "args" => ["runner", "acp", "--home", home]} = supplied["acp"]
    assert home == Loopyard.path("runner")
    assert LocalRunner.with_bridge("remote", facts, exe) == facts
    assert LocalRunner.with_bridge("local", facts, nil) == facts
    assert LocalRunner.with_bridge("local", supplied, "/another") == supplied
  end

  test "OpenAI's models are said as people say them" do
    assert LoopyardWeb.UI.Words.model_name("gpt-6.3-astra") == "GPT-6.3 Astra"
    assert LoopyardWeb.UI.Words.model_name("claude-sonnet-5-5") == "Sonnet 5.5"
  end

  test "signing in again is only for a Codex account that is there", %{conn: conn} do
    {:ok, claude} = Accounts.add("Claude test", "sk-ant-oat01-" <> String.duplicate("b", 40))
    on_exit(fn -> Accounts.remove(claude.id) end)

    assert {:error, {:live_redirect, %{to: "/inference"}}} =
             live(conn, ~p"/accounts/#{claude.id}/codex")
  end

  test "a machine says which coding agents it has, and installs one it lacks", ctx do
    {:ok, machine, _html} = live(ctx.conn, ~p"/machines/#{ctx.machine.id}/software")
    assert has_element?(machine, "#machine-coding-agents #coding-agent-claude")
    assert has_element?(machine, "#machine-coding-agents #coding-agent-codex")
    # With what they need beside them: Loopyard's own runner, and Node.
    assert has_element?(machine, "#machine-coding-agents #software-runner", "Runs the agents")
    assert has_element?(machine, "#machine-coding-agents #software-node", "What Codex runs on")

    # The test runner says nothing of how to start one (no "acp" fact): it is
    # told so, rather than left waiting.
    unless get_in(Machines.facts(ctx.machine.id), ["acp", "agents", "codex-acp"]) do
      html = machine |> element("#coding-agent-codex button", "Install") |> render_click()
      assert html =~ "too old to install agents" or html =~ "Installing"
    end
  end

  test "a machine's page says calmly what went back, and what the machine lacks", ctx do
    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})
    Loopyard.AgentVersions.worked("codex", "2.16.1")
    {:held, "2.16.1"} = Loopyard.AgentVersions.hold("codex", "2.17.0")

    Machines.learned(
      ctx.machine.id,
      &Map.put(&1, "needs", %{"command-line-tools" => "missing", "git" => "missing"})
    )

    eventually(fn -> Machines.facts(ctx.machine.id)["needs"] end)

    {:ok, machine, html} = live(ctx.conn, ~p"/machines/#{ctx.machine.id}/software")

    assert has_element?(
             machine,
             "#coding-agent-codex",
             "Codex 2.17.0 did not work, so every machine went back to 2.16.1"
           )

    assert html =~ "This Mac has no command line tools"
    assert html =~ "xcode-select --install"
    # The tools bring git: it is not said twice.
    refute html =~ "has no git"
    # Calm: no warning tone on the line that went back.
    refute has_element?(machine, "#coding-agent-codex .text-warn")

    Machines.learned(
      ctx.machine.id,
      &Map.put(&1, "needs", %{"command-line-tools" => "here", "git" => "here"})
    )

    eventually(fn -> Machines.facts(ctx.machine.id)["needs"]["git"] == "here" end)
    {:ok, _machine, html} = live(ctx.conn, ~p"/machines/#{ctx.machine.id}/software")
    refute html =~ "command line tools"
  end

  test "Claude Code's version is the one agents run, never its name" do
    v = &Loopyard.Claude.current_version/1
    kept = %{"acp" => %{"versions" => %{"claude" => %{"2.1.340" => "/t/a", "2.1.346" => "/t/b"}}}}
    assert v.(%{"claude" => "2.1.346 (Claude Code)"}) == "2.1.346"
    # Only its name on the PATH: the newest the machine keeps.
    assert v.(Map.put(kept, "claude", "Claude Code")) == "2.1.346"
    # None on the PATH, one fetched into Loopyard's tools or its updater's folder.
    assert v.(kept) == "2.1.346"
    assert v.(%{"claude" => "Claude Code"}) == nil
  end

  test "a machine whose Claude Code says no version is not shown one", ctx do
    Machines.learned(ctx.machine.id, fn facts ->
      facts |> Map.put("claude", "Claude Code") |> Map.delete("acp")
    end)

    eventually(fn -> Machines.facts(ctx.machine.id)["claude"] == "Claude Code" end)
    {:ok, machine, _html} = live(ctx.conn, ~p"/machines/#{ctx.machine.id}/software")
    assert has_element?(machine, "#coding-agent-claude", "Installed, version not read")
    refute has_element?(machine, "#coding-agent-claude button", "Install")

    # Kept by Loopyard (not on the PATH): its version.
    Machines.learned(ctx.machine.id, fn facts ->
      facts
      |> Map.delete("claude")
      |> Map.put("acp", %{"versions" => %{"claude" => %{"2.1.346" => "/t/claude"}}})
    end)

    eventually(fn -> Machines.facts(ctx.machine.id)["claude"] == nil end)
    {:ok, machine, _html} = live(ctx.conn, ~p"/machines/#{ctx.machine.id}/software")
    assert has_element?(machine, "#coding-agent-claude", "2.1.346")
  end

  test "an install runs as a process of its own on the machine" do
    facts = %{
      "home" => "/h",
      "acp" => %{
        "command" => "/bin/loopyard",
        "args" => ["runner", "acp", "--home", "/h/r"],
        "env" => %{}
      }
    }

    assert %{cmd: "/bin/loopyard", args: ["runner", "install-agent", "codex"], cwd: "/h"} =
             Loopyard.Installs.spec(facts, "codex")

    assert Loopyard.Installs.spec(%{}, "codex") == nil
    assert Loopyard.Installs.proc?("install-codex-abc")
    refute Loopyard.Installs.proc?("abc.1")
  end
end
