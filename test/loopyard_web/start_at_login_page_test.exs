defmodule LoopyardWeb.StartAtLoginPageTest do
  # Start at login on a machine's page: the row shows what the machine
  # said (its "login" fact), the line under it what a restart does there,
  # and only an owner changes it. Machines are attached as the test process,
  # so what the page sends a runner arrives here.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias LoopyardRunner.Login.Fake

  @endpoint LoopyardWeb.Endpoint

  setup do
    {machine, _link} = joined("boot-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn()), mac: machine}
  end

  defp attach(ctx, login) do
    facts = if login, do: %{"login" => login}, else: %{}
    :ok = Machines.attach(ctx.mac.id, self(), facts, [], :direct)
  end

  defp page(conn, ctx) do
    {:ok, view, _html} = live(conn, "/machines/#{ctx.mac.id}/settings")
    view
  end

  defp row(view), do: view |> element("#setting-login-page") |> render() |> text()
  defp line(view), do: view |> element("#start-at-login-line") |> render() |> text()

  defp text(html),
    do: html |> String.replace(~r/<[^>]*>/, " ") |> String.split() |> Enum.join(" ")

  @on %{"service" => "on", "self" => "service", "auto_login" => false, "filevault" => false}

  test "on, with and without automatic login, and with FileVault", ctx do
    attach(ctx, %{@on | "auto_login" => true})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Start at login On"
    assert line(view) == "After a restart this Mac logs in and Loopyard comes back by itself."

    attach(ctx, @on)
    view = page(ctx.conn, ctx)
    assert line(view) =~ "After a restart this Mac waits at its login window"
    assert line(view) =~ "turn on automatic login there"

    attach(ctx, %{@on | "filevault" => true})
    view = page(ctx.conn, ctx)
    assert line(view) =~ "macOS does not allow automatic login with FileVault"
    assert line(view) =~ "someone must unlock this Mac after a restart"

    # Calm: nothing in a warning colour when all is as it should be.
    refute render(view) =~ "text-brand-amber"
  end

  test "off, by hand, and on from the next login say what is true", ctx do
    attach(ctx, %{@on | "service" => "off"})
    assert row(page(ctx.conn, ctx)) =~ "Off"
    assert line(page(ctx.conn, ctx)) =~ "keeps running until this Mac restarts"

    attach(ctx, %{"service" => "none", "self" => "hand", "installable" => true})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Off"

    assert line(view) ==
             "Started by hand in Terminal; it will not come back after this Mac restarts."

    # Not coming back after a restart is the exception, and says so in colour.
    assert view |> element("#start-at-login-line") |> render() =~ "text-brand-amber"

    attach(ctx, %{@on | "service" => "waiting", "self" => "hand"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "On"
    assert line(view) =~ "It starts at the next login; until then it runs in Terminal."
  end

  test "a runner from before this shows it can be set once it is updated", ctx do
    attach(ctx, nil)
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Needs an update"
    assert line(view) =~ "older Loopyard"
    view |> element("#setting-login-page") |> render_click()
    refute has_element?(view, "#login-change")
  end

  test "a change launchd refused is the one thing in colour", ctx do
    attach(ctx, Map.put(@on, "error", "launchd would not turn it off: 5: Input/output error"))
    view = page(ctx.conn, ctx)
    assert line(view) =~ "It could not be changed: launchd would not turn it off"
    assert view |> element("#start-at-login-line") |> render() =~ "text-brand-amber"
  end

  test "an owner turns it off and on from the row; the machine is asked", ctx do
    attach(ctx, @on)
    view = page(ctx.conn, ctx)
    view |> element("#setting-login-page") |> render_click()
    assert render(view) =~ "Turned off, Loopyard keeps running until this Mac restarts"
    view |> element("#login-change", "Turn off") |> render_click()
    assert_receive {:send, {:set_login, false}}

    attach(ctx, %{"service" => "none", "self" => "hand", "installable" => true})
    view = page(ctx.conn, ctx)
    view |> element("#setting-login-page") |> render_click()
    assert render(view) =~ "from the next one"
    view |> element("#login-change", "Turn on") |> render_click()
    assert_receive {:send, {:set_login, true}}
  end

  test "a member sees it and cannot change it", ctx do
    attach(ctx, @on)
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    view = page(member, ctx)
    assert row(view) =~ "On"
    view |> element("#setting-login-page") |> render_click()
    assert render(view) =~ "Only an owner changes this."
    refute has_element?(view, "#login-change")
    render_hook(view, "login", %{"id" => ctx.mac.id, "on" => "false"})
    refute_receive {:send, {:set_login, _}}, 100
  end

  defp local(ctx, opts) do
    port = Application.get_env(:loopyard, :port)
    label = "ai.loopyard.local-#{port}"
    dir = Path.join(System.tmp_dir!(), "login-page-#{System.unique_integer([:positive])}")
    Fake.stop()

    {:ok, _} =
      Fake.start(
        # Started from Terminal, XPC_SERVICE_NAME names no launchd job.
        [
          dir: dir,
          env:
            if(opts[:hand],
              do: %{"USER" => "ana"},
              else: %{"USER" => "ana", "XPC_SERVICE_NAME" => label}
            )
        ] ++
          Keyword.take(opts, [:submitted, :loaded, :disabled])
      )

    if file = opts[:file] do
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, label <> ".plist"), file)
    end

    if Keyword.get(opts, :packed, true) do
      Application.put_env(
        :loopyard,
        :login_spec,
        Loopyard.CLI.login_spec("/Users/ana/.local/bin/loopyard", [lan: true], port)
      )
    end

    on_exit(fn ->
      Fake.stop()
      Application.delete_env(:loopyard, :login_spec)
      File.rm_rf!(dir)
    end)

    Machines.local()
    :ok = Machines.attach("local", self(), %{}, [], :local)
    {:ok, view, _html} = live(ctx.conn, "/machines/local/settings")
    {view, label, dir}
  end

  test "this server, kept by loopyard-live: will not come back, in colour, and adds itself",
       ctx do
    port = Application.get_env(:loopyard, :port)

    {view, label, dir} =
      local(ctx, submitted: MapSet.new(["ai.loopyard.local-#{port}"]))

    assert row(view) =~ "Off"
    assert line(view) =~ "Started by loopyard-live"
    assert line(view) =~ "it will not come back after this Mac restarts"
    assert view |> element("#start-at-login-line") |> render() =~ "text-brand-amber"
    # This machine is not renamed, set up again or removed here.
    refute has_element?(view, "#rename-machine")

    view |> element("#setting-login-page") |> render_click()
    assert render(view) =~ "its next deploy hands it over"
    view |> element("#login-change", "Turn on") |> render_click()

    # Written and turned on, never loaded: loopyard-live's job keeps serving.
    assert File.read!(Path.join(dir, label <> ".plist")) =~ "<string>--lan</string>"
    for [_, verb | _] <- Fake.calls(), do: refute(verb in ["bootout", "bootstrap", "remove"])

    {:ok, view, _html} = live(ctx.conn, "/machines/local/settings")
    assert row(view) =~ "On"
    assert line(view) =~ "It starts at the next login; until then loopyard-live keeps it running"
    refute view |> element("#start-at-login-line") |> render() =~ "text-brand-amber"
  end

  test "this server, started by hand: the same offer, kept in Terminal until the next login",
       ctx do
    {view, label, dir} = local(ctx, hand: true)

    assert line(view) ==
             "Started by hand in Terminal; it will not come back after this Mac restarts."

    view |> element("#setting-login-page") |> render_click()
    view |> element("#login-change", "Turn on") |> render_click()
    assert File.exists?(Path.join(dir, label <> ".plist"))
    {:ok, view, _html} = live(ctx.conn, "/machines/local/settings")
    assert line(view) =~ "until then it runs in Terminal"
  end

  test "this server, from a checkout: a development server, nothing to press", ctx do
    {view, _label, _dir} = local(ctx, packed: false)

    assert line(view) ==
             "This is a development server; start at login is for an installed Loopyard."

    view |> element("#setting-login-page") |> render_click()
    refute has_element?(view, "#login-change")
  end

  test "this server, kept by its own agent: on, calm, and off from the page", ctx do
    label = "ai.loopyard.local-#{Application.get_env(:loopyard, :port)}"
    {view, ^label, _dir} = local(ctx, loaded: MapSet.new([label]), file: "<plist/>")
    assert row(view) =~ "On"
    refute render(view) =~ "text-brand-amber"
    view |> element("#setting-login-page") |> render_click()
    view |> element("#login-change", "Turn off") |> render_click()
    assert ["/bin/launchctl", "disable", "gui/501/" <> label] in Fake.calls()
    for [_, verb | _] <- Fake.calls(), do: refute(verb in ["bootout", "remove"])
  end

  test "this server's row is an owner's to change", ctx do
    port = Application.get_env(:loopyard, :port)
    {_view, label, dir} = local(ctx, submitted: MapSet.new(["ai.loopyard.local-#{port}"]))
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, view, _html} = live(member, "/machines/local/settings")
    view |> element("#setting-login-page") |> render_click()
    assert render(view) =~ "Only an owner changes this."
    refute has_element?(view, "#login-change")
    render_hook(view, "login", %{"id" => "local", "on" => "true"})
    refute File.exists?(Path.join(dir, label <> ".plist"))
  end

  test "no long dashes in what the setting says" do
    for report <- [
          nil,
          @on,
          %{@on | "auto_login" => true},
          %{@on | "filevault" => true},
          %{@on | "service" => "off"},
          %{@on | "service" => "waiting", "self" => "hand"},
          %{"service" => "none", "self" => "hand", "installable" => true},
          %{"service" => "none", "self" => "hand", "installable" => false},
          %{"service" => "none", "self" => "submitted", "manager" => "ai.loopyard.local-4040"},
          %{"service" => "waiting", "self" => "submitted", "manager" => "ai.loopyard.local-4040"},
          %{"service" => "none", "self" => "other", "manager" => "com.example.keeper"},
          %{"service" => "unsupported"}
        ],
        server? <- [false, true],
        words = LoopyardWeb.MachinesLive.at_login(report, server?),
        text <- [words.value, words.line, words.detail],
        is_binary(text),
        do: refute(text =~ "—", text)
  end
end
