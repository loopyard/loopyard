defmodule LoopyardWeb.SignInSecurityReviewTest do
  @moduledoc """
  Red tests from an adversarial review of the sign-in changes
  (fcbbfbde..3c8a6411). Each test states what should hold and fails while
  the weakness is there. Nothing here fixes anything.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Plug.Conn

  alias Loopyard.{People, SignInLog}

  @endpoint LoopyardWeb.Endpoint
  @app "Mozilla/5.0 (iPhone) LoopyardShell/100"

  defp app(conn), do: put_req_header(conn, "user-agent", @app)
  defp install, do: "5161A111-#{System.unique_integer([:positive])}-4B7E-9E63"
  defp unique(name), do: "#{name} #{System.unique_integer([:positive])}"

  # A copy of the app, not signed in, pressing Connect on /welcome: it is
  # listed on every open Add a device page. Returns its view and digits.
  defp asking_app do
    {:ok, view, _html} = live(app(build_conn()), "/welcome")
    html = view |> element("#welcome-start") |> render_click()
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    {view, String.replace(shown, " ", "")}
  end

  # The index of the card showing `digits` on a page of asking cards.
  defp card_of(view, digits) do
    html = render(view)

    Regex.scan(~r/id="asking-(\d+)-digits"[^>]*aria-label="Code (\d{3}) (\d{3})"/, html)
    |> Enum.find_value(fn [_, n, a, b] -> if a <> b == digits, do: n end)
  end

  # As if the server had been started with --lan, so the pages show the
  # app's asking (as in `LoopyardWeb.ConnectTest`).
  defp listening_on_network do
    was = Application.get_env(:loopyard, LoopyardWeb.Endpoint)

    https = [
      ip: {0, 0, 0, 0},
      port: 4040,
      certfile: Loopyard.ServerKey.certfile(),
      keyfile: Loopyard.ServerKey.keyfile()
    ]

    Application.put_env(:loopyard, LoopyardWeb.Endpoint, Keyword.put(was, :https, https))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:loopyard, LoopyardWeb.Endpoint, was) end)
  end

  # The pass cookie's name over http, as `LoopyardWeb.Pass` names it.
  defp pass_cookie do
    case Application.get_env(:loopyard, :port, 4040) do
      4040 -> "_loopyard_pass"
      port -> "_loopyard_pass_#{port}"
    end
  end

  defp paired?(welcome), do: render(welcome) =~ ~s(id="welcome-paired")

  describe "Allow lands on the card it was pressed on" do
    # The Allow button once said which card by its position, resolved
    # against the list as it was when the click arrived. It now says the
    # card's own code (`phx-value-code`), and a card that moved is held
    # again before Allow takes a press (`LoopyardWeb.Asking`). Anyone can add and drop
    # cards (the app's asking is unauthenticated and broadcast to every Add
    # a device page), so a stranger who drops a card above the owner's,
    # while the owner's click is on its way, makes that click land on the
    # stranger's next card, which is long past its hold.
    test "dropping a card above the owner's does not turn the owner's Allow into the stranger's" do
      listening_on_network()
      owner = Loopyard.TestSession.conn(build_conn(), unique("Owner"))
      {:ok, page, _html} = live(owner, "/devices/new")

      {stranger_a, a} = asking_app()
      {mine, o} = asking_app()
      {stranger_b, b} = asking_app()

      # Past the hold every new card has before Allow takes a press.
      Process.sleep(120)

      # The owner compares the codes and finds theirs on card n.
      n = card_of(page, o)
      assert n != nil and card_of(page, b) == Integer.to_string(String.to_integer(n) + 1)

      # The stranger closes the card above it just before the click lands.
      Process.flag(:trap_exit, true)
      ref = Process.monitor(stranger_a.pid)
      Process.exit(stranger_a.pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}
      _ = render(page)

      # The owner's finger lands where their card was, which is now the
      # stranger's: that button says the stranger's code, and that card
      # has just moved, so it is not taken yet.
      render_click(page, "allow", %{"code" => b})

      refute paired?(stranger_b),
             "the stranger's device was allowed by a click on the owner's card"

      # Once the cards are still again, the owner's own Allow works.
      Process.sleep(120)
      render_click(page, "allow", %{"code" => o})
      assert paired?(mine)
      refute paired?(stranger_b)
    end

    test "the same holds on the /app page" do
      listening_on_network()
      owner = Loopyard.TestSession.conn(build_conn(), unique("Owner"))
      {:ok, page, _html} = live(owner, "/app")

      {stranger_a, a} = asking_app()
      {mine, o} = asking_app()
      {stranger_b, b} = asking_app()

      # Past the hold every new card has before Allow takes a press.
      Process.sleep(120)

      n = card_of(page, o)
      assert n != nil

      Process.flag(:trap_exit, true)
      ref = Process.monitor(stranger_a.pid)
      Process.exit(stranger_a.pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}
      _ = render(page)

      # The owner's finger lands where their card was, which is now the
      # stranger's: that button says the stranger's code, and that card
      # has just moved, so it is not taken yet.
      render_click(page, "allow", %{"code" => b})

      refute paired?(stranger_b),
             "the stranger's device was allowed by a click on the owner's card"

      # Once the cards are still again, the owner's own Allow works.
      Process.sleep(120)
      render_click(page, "allow", %{"code" => o})
      assert paired?(mine)
      refute paired?(stranger_b)
    end
  end

  describe "the pass is taken only when the device is removed" do
    # Pass: a pass that opens nothing is dropped whenever the install it
    # came with is not allowed here. `_loopyard_install` is not a __Host-
    # cookie, so a sibling host under the relay's domain (or anything on
    # another port of the same host) can set one in front of the app's.
    # Then the app's real, good pass is deleted though its device is still
    # allowed: signed out for good, which the module says only removing
    # the device may do.
    test "a good pass shown beside a foreign install id is not taken from the app" do
      install = install()

      home =
        build_conn()
        |> Loopyard.TestSession.conn(unique("Kept"))
        |> app()
        |> put_req_cookie("_loopyard_install", install)
        |> get("/people/me")

      {cookie, %{value: value}} =
        Enum.find(home.resp_cookies, fn {name, _} -> name =~ "loopyard_pass" end)

      tossed =
        build_conn()
        |> app()
        |> put_req_cookie(cookie, value)
        |> put_req_cookie("_loopyard_install", install())
        |> get("/people/me")

      refute match?(%{max_age: 0}, tossed.resp_cookies[cookie]),
             "the app's good pass was deleted because of the install cookie beside it"

      # And the device it belongs to is still allowed.
      assert People.allowed_install?(install)
    end
  end

  describe "the sign-in log keeps its record" do
    # Every refused pass is logged with the install and path exactly as
    # sent, by anyone, with no sign-in and no limit. The log is one
    # megabyte plus one rotated file, so a few hundred requests replace
    # the whole record of who was allowed or removed.
    test "strangers cannot wipe earlier lines out of the sign-in log" do
      marker = "review-marker-#{System.unique_integer([:positive])}"
      SignInLog.note("device-allowed", device: marker)

      junk = String.duplicate("A", 4_000)

      for _ <- 1..600 do
        build_conn()
        |> app()
        |> put_req_cookie(pass_cookie(), "k." <> String.duplicate("x", 43))
        |> put_req_cookie("_loopyard_install", junk)
        |> Plug.Test.init_test_session(%{})
        |> LoopyardWeb.Pass.call([])
      end

      kept =
        [SignInLog.path(), SignInLog.path() <> ".1"]
        |> Enum.map(&(File.read(&1) |> elem(1) |> to_string()))
        |> Enum.join()

      assert kept =~ marker, "unauthenticated requests rotated the record of a device out"
    end
  end

  describe "what a stranger can read" do
    # /welcome/trouble says whether the copy of the app asking was allowed
    # here before: it is how a lost sign-in is told apart from a new
    # device. That answer is only for the copy that names itself. Its
    # name is a random UUID the app makes and keeps in its own keychain,
    # never shown and never sent anywhere else, so naming another copy
    # means already having that copy's secret-grade name. Kept on purpose.
    # What must hold: a name that is not one allowed here says nothing.
    test "an install that was never allowed is told nothing about others" do
      install = install()

      build_conn()
      |> Loopyard.TestSession.conn(unique("Known"))
      |> app()
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")

      html =
        build_conn()
        |> app()
        |> put_req_cookie("_loopyard_install", install())
        |> get("/welcome/trouble")
        |> html_response(200)

      refute html =~ "Allowed here before"
    end

    # The command shown "at the computer Loopyard runs on" is shown to
    # anyone, through the relay too, and names the server's home folder
    # when it is not the default (before 137a073a it was shown only on the
    # computer itself).
    test "Trouble connecting does not show a stranger the server's home folder" do
      html = build_conn() |> get("/welcome/trouble") |> html_response(200)
      refute html =~ "--home"
    end
  end
end
