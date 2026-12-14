defmodule LoopyardWeb.SigninRacesReviewTest do
  @moduledoc """
  Red tests from a reliability and race review of the sign-in changes
  (fcbbfbde..3c8a6411). Each reproduces one confirmed way a transient event
  strands a device, or lets the wrong one in.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Device, Links, Pairing, People, Store, TestSession}

  @endpoint LoopyardWeb.Endpoint

  defp unique(name), do: "#{name} #{System.unique_integer([:positive])}"

  defp signed_in(name) do
    {person, device, secret} = TestSession.device(name, "owner")
    {Plug.Test.init_test_session(build_conn(), %{"device" => secret}), person, device}
  end

  defp install, do: "C0FFEE00-#{System.unique_integer([:positive])}-4B7E-9E63"

  defp app_device(name) do
    {person, device, _secret} = TestSession.device(name, "owner")
    install = install()
    :ok = People.installed(device, install)
    {person, People.device(device.id), install}
  end

  defp digits(html) do
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    String.replace(shown, " ", "")
  end

  # ---------------------------------------------------------------------------
  # 1. Allow is by position. The list moves under the person's finger.
  # ---------------------------------------------------------------------------

  describe "Add a device" do
    test "Allow pressed for the device in your hand never lets in another that moved into its place" do
      Process.flag(:trap_exit, true)
      {conn, _person, _device} = signed_in(unique("Ana"))
      {:ok, view, _html} = live(conn, "/devices/new?with=browser")
      [_, code] = Regex.run(~r"/join/([\w-]{40,})", view |> element("#made-qr") |> render())

      # My phone asks first (index 0); a stranger who also scanned asks second (index 1).
      {:ok, mine, html} = live(build_conn(), "/welcome?ask=#{code}")
      my_digits = digits(html)
      {:ok, stranger, html} = live(build_conn(), "/welcome?ask=#{code}")
      their_digits = digits(html)
      Process.sleep(120)

      html = render(view)
      assert html =~ ~s(id="asking-0-digits")
      # What the person is looking at: my code at 0, the stranger's at 1.
      assert view |> element("#asking-0-digits") |> render() =~
               String.slice(my_digits, 0, 3)

      # My phone's page drops its connection (screen locked, network
      # changed) in the moment before the press reaches the server.
      Process.exit(mine.pid, :kill)
      _ = :sys.get_state(Pairing)
      _ = render(view)

      # The press the person made, for the card that showed my code.
      render_click(view, "allow", %{"n" => "0"})

      refute render(stranger) =~ ~s(id="welcome-paired"),
             "the stranger's device was let in by an Allow pressed for another device"
    end
  end

  # ---------------------------------------------------------------------------
  # 2. The welcome page's POST after another tab or pane touched the session.
  # ---------------------------------------------------------------------------

  # Each request in a process of its own, as the server runs it: the CSRF
  # token is kept in the process dictionary.
  defp isolated(fun), do: fun |> Task.async() |> Task.await()

  defp post_without_skipping_csrf(after_conn, path, params) do
    isolated(fn ->
      conn =
        after_conn
        |> recycle()
        |> Plug.Adapters.Test.Conn.conn(:post, path, params)
        # As a real request: build_conn/0 turns the forgery check off.
        |> Map.update!(:private, &Map.delete(&1, :plug_skip_csrf_protection))

      try do
        {:ok, @endpoint.call(conn, @endpoint.init([]))}
      rescue
        error -> {:error, error}
      end
    end)
  end

  describe "the welcome page signing in once allowed" do
    test "control: with nothing else open, the allowed page's POST signs the device in" do
      {_conn, person, _device} = signed_in(unique("Ben"))
      page = isolated(fn -> get(build_conn(), "/welcome") end)
      {:ok, waiting, _html} = live(page)
      html = waiting |> element("#welcome-start") |> render_click()
      :ok = Pairing.allow(digits(html), person)
      html = render(waiting)
      [_, code] = Regex.run(~r{action="/join/([^"/]+)"}, html)
      [_, token] = Regex.run(~r{name="_csrf_token" value="([^"]+)"}, html)

      assert {:ok, done} =
               post_without_skipping_csrf(page, "/join/#{code}", %{"_csrf_token" => token})

      assert done.status == 302
    end

    test "a second tab or pane opened while waiting does not make the allowed page's sign-in fail" do
      {_conn, person, _device} = signed_in(unique("Cy"))
      page = isolated(fn -> get(build_conn(), "/welcome") end)
      {:ok, waiting, _html} = live(page)
      html = waiting |> element("#welcome-start") |> render_click()

      # Another tab (or pane) of the same browser opens any page: the gate
      # starts its session afresh and the sign-in page renders again.
      other = isolated(fn -> page |> recycle() |> get("/") end)
      assert redirected_to(other) =~ "/welcome"
      other = isolated(fn -> other |> recycle() |> get("/welcome") end)

      :ok = Pairing.allow(digits(html), person)
      html = render(waiting)
      [_, code] = Regex.run(~r{action="/join/([^"/]+)"}, html)
      [_, token] = Regex.run(~r{name="_csrf_token" value="([^"]+)"}, html)

      result = post_without_skipping_csrf(other, "/join/#{code}", %{"_csrf_token" => token})

      assert match?({:ok, %{status: 302}}, result),
             "the allowed page's POST was refused: #{inspect(result |> elem(1) |> Map.get(:__struct__))}"
    end

    test "an Allow that reaches the page just before its connection drops is not lost" do
      Process.flag(:trap_exit, true)
      {_conn, person, _device} = signed_in(unique("Dee"))
      page = get(build_conn(), "/welcome")
      {:ok, waiting, _html} = live(page)
      html = waiting |> element("#welcome-start") |> render_click()

      # Allowed on Add a device, which then says the device is signed in.
      :ok = Pairing.allow(digits(html), person)
      assert render(waiting) =~ ~s(id="welcome-paired")
      [_, code] = Regex.run(~r{action="/join/([^"/]+)"}, render(waiting))

      # The phone's screen had locked: the diff never arrived, the socket
      # is closed, and the page joins again when it wakes.
      Process.exit(waiting.pid, :kill)
      # The same page joining again: the same signed page it was served as.
      {:ok, _again, html} = live(page)

      # The link that would sign it in is still good, and nobody has it.
      assert {:ok, %{"kind" => "device"}} = Links.peek(code)

      assert html =~ ~s(id="welcome-paired") or html =~ "Allowed",
             "the device was allowed, but the page that came back asks it to connect again"
    end
  end

  # ---------------------------------------------------------------------------
  # 3. Sessions: eight at most, newest first.
  # ---------------------------------------------------------------------------

  describe "sessions of one device" do
    test "panes signing in together never sign out a pane already signed in" do
      {_person, device, install} = app_device(unique("Eve"))
      pass = People.pass_for(device)

      # The app comes back after a restart with three windows of three
      # panes, at an address where it has no session: nine at once.
      secrets =
        1..9
        |> Task.async_stream(fn _ -> People.enter(pass, install) end, max_concurrency: 9)
        |> Enum.map(fn {:ok, {:ok, secret}} -> secret end)

      dead = Enum.count(secrets, &(People.authenticate(&1) == nil))
      assert dead == 0, "#{dead} of the panes' sessions were signed out as the others signed in"
    end

    test "a session at one address survives the app signing in at others" do
      {_person, device, install} = app_device(unique("Fay"))
      pass = People.pass_for(device)
      {:ok, relay} = People.enter(pass, install)

      # Home Wi-Fi, a café, a phone hotspot, Tailscale, localhost, and the
      # panes of each: eight more sign-ins, each at somewhere new.
      for _ <- 1..8, do: {:ok, _} = People.enter(pass, install)

      assert People.authenticate(relay) != nil,
             "the app's session through the relay was dropped by sign-ins elsewhere"
    end

    test "a sign-in that loses the race with removing the device says so" do
      {_person, device, install} = app_device(unique("Gus"))
      pass = People.pass_for(device)

      # The device is removed while the app is signing in: the removal's
      # write is first in line, the sign-in's right behind it.
      :sys.suspend(Store)

      try do
        remover = Task.async(fn -> People.remove_device(device.id) end)
        wait_queue(Store, 1)
        enter = Task.async(fn -> People.enter(pass, install) end)
        wait_queue(Store, 2)
        :sys.resume(Store)
        Task.await(remover)

        assert Task.await(enter) == :error,
               "enter/2 said the app was let in to a device that was gone"

        assert Store.get(Device, device.id) == nil
      after
        :sys.resume(Store)
      end
    end
  end

  defp wait_queue(name, n, tries \\ 500) do
    {:message_queue_len, len} = Process.info(Process.whereis(name), :message_queue_len)

    cond do
      len >= n ->
        :ok

      tries == 0 ->
        flunk("queue never reached #{n}")

      true ->
        Process.sleep(2)
        wait_queue(name, n, tries - 1)
    end
  rescue
    ErlangError -> :ok
  end

  # The Allow kept for a page coming back is for that page only: a new
  # page with the same session (another tab, a copy of the cookie) is not
  # handed the sign-in.
  test "an Allow kept for its page is not handed to another page of the same session" do
    Process.flag(:trap_exit, true)
    {_conn, person, _device} = signed_in(unique("Eve"))
    page = get(build_conn(), "/welcome")
    {:ok, waiting, _html} = live(page)
    html = waiting |> element("#welcome-start") |> render_click()
    :ok = Pairing.allow(digits(html), person)
    Process.exit(waiting.pid, :kill)

    {:ok, _other, html} = live(page |> recycle(), "/welcome")
    refute html =~ ~s(id="welcome-paired")
  end
end
