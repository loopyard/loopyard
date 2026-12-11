defmodule LoopyardWeb.PeopleTest do
  # People, devices and links are the one set the whole server shares.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Plug.Conn, only: [get_session: 2]

  alias Loopyard.{Links, Pairing, People, TestSession}

  @endpoint LoopyardWeb.Endpoint

  defp unique(name), do: "#{name} #{System.unique_integer([:positive])}"

  defp signed_in(name, role \\ "owner") do
    {person, device, secret} = TestSession.device(name, role)
    {Plug.Test.init_test_session(build_conn(), %{"device" => secret}), person, device}
  end

  describe "links" do
    test "a link works once, and looking at it does not use it up" do
      code = Links.mint("person", %{}, 60_000)
      assert {:ok, %{"kind" => "person"}} = Links.peek(code)
      assert {:ok, %{"kind" => "person"}} = Links.peek(code)
      assert {:ok, _} = Links.redeem(code)
      assert :error = Links.redeem(code)
      assert :error = Links.peek(code)
    end

    test "of many who try at once, exactly one gets in" do
      code = Links.mint("person", %{}, 60_000)

      results =
        1..20
        |> Enum.map(fn _ -> Task.async(fn -> Links.redeem(code) end) end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    end

    test "a link that has run out, or was never made, does nothing" do
      assert :error = Links.redeem(Links.mint("person", %{}, -1))
      assert :error = Links.peek("nope")
      assert :error = Links.peek("../../etc/passwd")
      assert :error = Links.peek(String.duplicate("a", 43))
    end

    test "what is kept is the code's hash in an owner-only file, never the code" do
      code = Links.mint("device", %{person_id: "p"}, 60_000)
      dir = Loopyard.path("links")
      files = File.ls!(dir)
      refute Enum.any?(files, &String.contains?(&1, code))
      for file <- files, do: refute(File.read!(Path.join(dir, file)) =~ code)
      assert Enum.all?(files, &(Bitwise.band(File.stat!(Path.join(dir, &1)).mode, 0o077) == 0))
      Links.cancel(code)
      assert :error = Links.peek(code)
    end
  end

  describe "getting in" do
    test "the page a link opens says what it is for, and a preview of it spends nothing" do
      code = Links.mint("person", %{}, 60_000)

      for path <- ["/join/#{code}", "/join/#{code}/you", "/join/#{code}"] do
        assert html_response(get(build_conn(), path), 200) =~ ~r/connected|invited/
      end

      assert html_response(get(build_conn(), "/join/#{code}/you"), 200) =~ "invited"

      assert {:ok, _} = Links.peek(code)
    end

    test "the first page says you have arrived and shows the server; the next asks who you are" do
      code = Links.mint("person", %{}, 60_000)

      # Over the network, past the browser's warning: that it worked, and
      # the server that was reached, before anything is asked.
      html = html_response(get(build_conn(), "https://10.0.1.77:4040/join/#{code}"), 200)
      assert html =~ "securely connected"
      assert html =~ ~s(id="join-server")
      assert html =~ "10.0.1.77:4040"
      assert html =~ "Encrypted"
      tail = Loopyard.ServerKey.pin() |> String.replace_suffix("=", "") |> String.slice(-8, 8)
      assert html =~ tail
      refute html =~ ~s(name="name")
      # One button on, and the steps: here, then to come.
      assert html =~ ~s(id="join-continue" href="/join/#{code}/you")
      assert html =~ ~s(id="join-steps")
      assert html =~ "Reach" and html =~ "Your name"

      # On the machine itself there was no warning to explain: it asks the
      # name straight away.
      html = html_response(get(build_conn(), "/join/#{code}"), 200)
      assert html =~ ~s(name="name")
      refute html =~ "securely connected"

      # The second step asks the name.
      html = html_response(get(build_conn(), "/join/#{code}/you"), 200)
      assert html =~ ~s(name="name")
      refute html =~ ~s(id="join-server")

      # The first owner is shown that their Claude account comes next.
      owner = Links.mint("owner", 60_000)
      # (Only on a Loopyard with no account yet.)
      shown = html_response(get(build_conn(), "https://10.0.1.77:4040/join/#{owner}"), 200)
      assert shown =~ "Your name"
      assert shown =~ "Claude account" == (Loopyard.Accounts.list() == [])
      Links.cancel(owner)

      # A link that no longer works shows no steps and no server.
      gone = html_response(get(build_conn(), "/join/#{String.duplicate("a", 43)}"), 410)
      refute gone =~ ~s(id="join-steps")
      refute gone =~ ~s(id="join-server")
    end

    test "someone invited says their name once and is in, on this device only" do
      code = Links.mint("person", %{}, 60_000)
      name = unique("Ana")

      conn = post(build_conn(), "/join/#{code}", %{"name" => "  #{name}  "})
      assert redirected_to(conn) == "/"
      assert person = Enum.find(People.list(), &(&1.name == name))
      assert person.role == "member"
      assert [device] = People.devices(person.id)
      assert {^person, ^device} = People.authenticate(get_session(conn, "device"))

      # The session holds the device's secret; what is kept is its hash.
      refute device.token_hash == get_session(conn, "device")
      assert html_response(get(recycle(conn), "/fleet"), 200)

      # The link is spent: a second person gets nothing from it.
      again = post(build_conn(), "/join/#{code}", %{"name" => unique("Eve")})
      html = html_response(again, 410)
      assert html =~ "no longer works"
      refute get_session(again, "device")

      # It says what may have happened and the ways on from here.
      assert html =~ "Someone else may have opened it first"
      assert html =~ ~s(href="/welcome")
      assert html =~ "loopyard open"
    end

    test "a name already taken costs nothing: the link still works with another" do
      {_conn, taken, _device} = signed_in(unique("Sam"), "member")
      code = Links.mint("person", %{}, 60_000)

      conn = post(build_conn(), "/join/#{code}", %{"name" => String.upcase(taken.name)})
      assert html_response(conn, 200) =~ "already called"
      assert {:ok, _} = Links.peek(code)
      assert redirected_to(post(build_conn(), "/join/#{code}", %{"name" => unique("Sam")})) == "/"
    end

    test "a second device is one page: sign in as who you are, one button" do
      {_conn, person, first} = signed_in(unique("Brad"))
      code = Links.mint("device", %{person_id: person.id}, 60_000)

      page =
        build_conn()
        |> Plug.Conn.put_req_header(
          "user-agent",
          "Mozilla/5.0 (iPhone; CPU iPhone OS 19_0) Safari/604.1"
        )
        |> get("https://10.0.1.77:4040/join/#{code}")

      html = html_response(page, 200)
      assert html =~ "as #{person.name}"
      assert html =~ ~s(id="join-device")
      refute html =~ ~s(name="name")
      # No steps, no server card, no talk of devices.
      refute html =~ ~s(id="join-steps")
      refute html =~ ~s(id="join-server")
      refute html =~ "this device"
      assert html =~ "Connected securely"

      conn =
        build_conn()
        |> Plug.Conn.put_req_header(
          "user-agent",
          "Mozilla/5.0 (iPhone; CPU iPhone OS 19_0) Safari/604.1"
        )
        |> post("/join/#{code}", %{})

      assert redirected_to(conn) == "/"
      assert [^first, second] = People.devices(person.id)
      assert second.name == "Safari on iPhone" and second.kind == "phone"
      assert length(People.list() |> Enum.filter(&(&1.name == person.name))) == 1
    end

    test "the first person is set up as the owner by the link made on the server's machine" do
      text = Loopyard.Application.sign_in_link(4040)
      assert [_, code] = Regex.run(~r{http://localhost:4040/join/([\w-]+)}, text)
      assert {:ok, %{"kind" => kind}} = Links.peek(code)
      # With people here already it signs a device in as the owner; on a new
      # Loopyard it makes the first person.
      assert kind == if(People.any?(), do: "device", else: "owner")

      # The command runs beside the server, so it reads people from its files.
      on_disk = Loopyard.Store.on_disk(Loopyard.Person)
      assert Enum.map(on_disk, & &1.id) == Enum.map(People.list(), & &1.id)
      assert Loopyard.Application.sign_in_link(4040, []) =~ "Set Loopyard up"

      # For another device the link goes by way of the guide, with the
      # server's address and the code after the #.
      {text, far} = Loopyard.Application.sign_in(4040, on_disk, ["https://10.0.1.77:4040"])
      assert "https://loopyard.ai/open?to=" <> encoded = far
      assert "https://10.0.1.77:4040/join/" <> far_code = URI.decode_www_form(encoded)
      refute far =~ "#"
      assert text =~ far and text =~ "http://localhost:4040/join/#{far_code}"
      assert {:ok, _} = Links.peek(far_code)
      assert {_text, nil} = Loopyard.Application.sign_in(4040, on_disk, [])

      # Whoever passes the link on (an agent that started the server, say)
      # is told what to tell the person.
      assert text =~ "If you are passing this on"
      assert text =~ "certificate"
      assert Loopyard.Application.sign_in_link(4040, on_disk) =~ "Sign in as"

      code = Links.mint("owner", 60_000)
      name = unique("Root")

      assert html_response(get(build_conn(), "/join/#{code}/you"), 200) =~
               "this Loopyard is yours"

      # The first owner's setup goes on to their Claude account.
      # (Unless this Loopyard has one already.)
      next = if Loopyard.Accounts.list() == [], do: "/accounts/new", else: "/"
      assert redirected_to(post(build_conn(), "/join/#{code}", %{"name" => name})) == next

      assert %{role: "owner"} = Enum.find(People.list(), &(&1.name == name))
    end

    test "a new Loopyard leads its owner on: the Claude account, then the first agent" do
      {conn, _person, _device} = signed_in(unique("Founder"))

      # Only while nothing has been made yet; the test server may not be new.
      if Loopyard.Agents.list() == [] and Loopyard.Accounts.list() == [] do
        {:ok, _view, html} = live(conn, "/accounts/new")
        assert html =~ "Set up Loopyard"
        assert html =~ ~s(aria-current="step") and html =~ "Claude account"
      end

      # The steps name all four, start to finish.
      assert LoopyardWeb.JoinHTML.owner_steps() ==
               ["Reach your Loopyard", "Your name", "Claude account", "First agent"]
    end

    test "the sign-in page says the one thing to do for where it was opened, and no machine's name" do
      signed_in(unique("Someone"))
      name = Loopyard.Machines.local().name

      # From elsewhere: the code to type where someone is signed in.
      {:ok, _view, html} = live(build_conn(), "https://studio.example.test/welcome")
      refute html =~ name
      refute html =~ ~s(id="welcome-here")
      assert html =~ ~s(id="welcome-allow")
      refute html =~ "loopyard open"

      # On the computer it runs on: first the command to paste, as it is.
      {:ok, _view, html} = live(build_conn(), "http://localhost/welcome")
      refute html =~ name
      assert html =~ ~s(id="welcome-here")

      assert html =~
               Phoenix.HTML.html_escape(Loopyard.CLI.link_command())
               |> Phoenix.HTML.safe_to_string()
    end

    test "a device with no link shows a code, and gets in when someone signed in allows it" do
      {conn, person, _device} = signed_in(unique("Lee"))
      {:ok, waiting, html} = live(build_conn(), "/welcome")
      # It says where the device has arrived, then what to do, in order.
      assert html =~ "Sign in to Loopyard"
      assert html =~ "Add a device"
      [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, render(waiting))

      # The code is typed on Add a device, one of the ways in there.
      {:ok, people, _html} = live(conn, "/people/devices/new?with=code")

      # A code nobody is showing finds nothing.
      assert people |> form("#check", %{digits: "000 000"}) |> render_submit() =~
               "No device is showing that code"

      html = people |> form("#check", %{digits: shown}) |> render_submit()
      assert html =~ shown and html =~ "Allow"
      digits = String.replace(shown, " ", "")
      people |> element(~s(button[phx-value-digits="#{digits}"]), "Allow") |> render_click()

      # The waiting page is sent on to a link that works once.
      {path, _flash} = assert_redirect(waiting)
      [_, code] = Regex.run(~r"^/join/([^/]+)/you$", path)
      assert {:ok, %{"kind" => "device", "person_id" => id}} = Links.peek(code)
      assert id == person.id

      # The code is spent with it.
      assert Pairing.waiting(shown) == nil
    end

    test "the code a waiting device shows can be scanned, which asks before allowing" do
      {conn, person, _device} = signed_in(unique("Sam"))
      {:ok, waiting, _html} = live(build_conn(), "/welcome")
      html = render(waiting)
      [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
      digits = String.replace(shown, " ", "")
      # The page shows no code to scan: the digits are enough to type.
      refute html =~ ~s(id="welcome-qr")

      # Scanned by someone not signed in, it lets nobody in.
      assert redirected_to(get(build_conn(), "/people/allow/#{digits}")) == "/welcome"

      # Scanned by someone signed in, it shows what is asking and its code.
      {:ok, people, html} = live(conn, "/people/allow/#{digits}")
      assert html =~ "Let this device in as #{person.name}?" and html =~ shown
      people |> element("#allow") |> render_click()
      assert_patch(people, "/people")

      {path, _flash} = assert_redirect(waiting)
      assert path =~ ~r"^/join/[^/]+/you$"

      # A code nothing is showing says so.
      {:ok, _people, html} = live(conn, "/people/allow/000000")
      assert html =~ "That code is not waiting any more"

      # Turned away, the waiting device is told, and can ask again.
      {:ok, waiting, _html} = live(build_conn(), "/welcome")
      [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, render(waiting))
      {:ok, people, _html} = live(conn, "/people/allow/#{String.replace(shown, " ", "")}")
      people |> element("#deny") |> render_click()
      assert render(waiting) =~ "This device was not allowed"
      assert Pairing.waiting(shown) == nil
    end

    test "someone with one device is offered their phone, which makes a link at once" do
      {conn, person, _device} = signed_in(unique("Uma"))
      {:ok, _home, html} = live(conn, "/")

      assert html =~ "Use Loopyard on your other devices" and
               html =~ ~s(href="/people/devices/new")

      {:ok, people, _html} = live(conn, "/people/devices/new?with=browser")
      html = render(people)
      assert html =~ ~s(id="made") and html =~ "/join/"
      [_, code] = Regex.run(~r"/join/([A-Za-z0-9_-]{20,})", html)
      assert {:ok, %{"kind" => "ask", "person_id" => id}} = Links.peek(code)
      assert id == person.id
    end

    test "the sign-in page on a Loopyard with people lets nobody in by itself" do
      {:ok, view, _html} = live(build_conn(), "/welcome")
      refute render(view) =~ "<form"
      refute render(view) =~ "<input"
    end
  end

  describe "the People page" do
    test "an owner invites someone with a link; a member cannot" do
      {conn, _owner, _device} = signed_in(unique("Olu"))
      {:ok, view, html} = live(conn, "/people")
      assert html =~ ~s(phx-click="invite")
      render_click(view, "invite", %{})
      [_, code] = Regex.run(~r"/join/([\w-]{40,})", view |> element("#made-link") |> render())
      assert {:ok, %{"kind" => "person"}} = Links.peek(code)

      # Cancelled, it stops working.
      view |> element("button", "Cancel this link") |> render_click()
      assert :error = Links.peek(code)

      {member, _person, _device} = signed_in(unique("Mia"), "member")
      {:ok, view, html} = live(member, "/people")
      refute html =~ ~s(phx-click="invite")
      render_click(view, "invite", %{})
      refute has_element?(view, "#made-link")
    end

    test "adding a device is its own page; scanning its code asks, and only Allow lets it in" do
      {conn, person, _device} = signed_in(unique("Kai"), "member")
      {:ok, me, _html} = live(conn, "/people/me")
      assert has_element?(me, ~s(a#add-device[href="/people/devices/new"]))

      # The page starts with the app; a browser is one press away.
      {:ok, view, _html} = live(conn, "/people/devices/new")
      assert has_element?(view, "#add-way", "iPhone, iPad and Mac")
      render_click(view, "with", %{"with" => "browser"})
      assert_patch(view, "/people/devices/new?with=browser")

      [_, code] = Regex.run(~r"/join/([\w-]{40,})", view |> element("#made-qr") |> render())
      assert {:ok, %{"kind" => "ask", "person_id" => id}} = Links.peek(code)
      assert id == person.id
      assert has_element?(view, "#made-qr svg")
      # A computer cannot scan: the same link is there to copy and send.
      assert has_element?(view, ~s(button#made-copy[data-text*="/join/#{code}"]))
      assert has_element?(view, ~s(#add-steps li[aria-current="step"]), "Open the link")

      # The other device opens the link: it is signed in as nobody, and sent
      # to wait with a code. This page says on what it was opened.
      ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 19_0) Safari/604.1"
      phone = Plug.Conn.put_req_header(build_conn(), "user-agent", ua)
      opened = get(phone, "/join/#{code}")
      assert redirected_to(opened) == "/welcome?ask=#{code}"
      refute get_session(opened, "device")
      assert render(view) =~ "Opened on Safari on iPhone"

      {:ok, waiting, html} = live(phone, "/welcome?ask=#{code}")
      assert html =~ "Now allow this device"
      [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, render(waiting))
      digits = String.replace(shown, " ", "")

      # Someone else in the room scans it too: both show up, each with its code.
      {:ok, stranger, _html} = live(build_conn(), "/welcome?ask=#{code}")
      [_, other] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, render(stranger))
      html = render(view)
      assert html =~ shown and html =~ other
      assert html =~ "More than one device is asking"

      # Allowing the right one signs it in; the other is turned away.
      view |> element(~s(button[phx-value-digits="#{digits}"]), "Allow") |> render_click()
      assert render(view) =~ "Safari on iPhone is signed in as #{person.name}"
      assert render(waiting) =~ ~s(id="welcome-paired")
      assert render(stranger) =~ "This device was not allowed"

      # The link asks no more.
      assert :error = Links.peek(code)
    end

    test "a device already signed in that scans the code is said to be, and nothing is asked" do
      {conn, person, _device} = signed_in(unique("Rin"))
      {:ok, view, _html} = live(conn, "/people/devices/new?with=browser")
      [_, code] = Regex.run(~r"/join/([\w-]{40,})", view |> element("#made-qr") |> render())
      refute render(view) =~ "made-link"
      refute render(view) =~ ~s(phx-click="pick")

      assert redirected_to(get(conn, "/join/#{code}")) == "/"
      assert render(view) =~ "was already signed in as #{person.name}"
    end

    test "removing a device signs it out at once, and its open pages close" do
      {conn, person, _device} = signed_in(unique("Noor"))
      {_person, phone, secret} = TestSession.device(person.name)
      phone_conn = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
      {:ok, on_phone, _html} = live(phone_conn, "/fleet")

      # Your own page lists your devices, each with a way to sign it out.
      {:ok, list, _html} = live(conn, "/people")
      assert has_element?(list, ~s(#people-list a[href="/people/me"]), person.name)
      {:ok, view, _html} = live(conn, "/people/me")
      assert render(view) =~ ~s(phx-value-id="#{phone.id}")
      assert has_element?(view, ~s(a#add-device[href="/people/devices/new"]))
      render_click(view, "remove_device", %{"id" => phone.id})

      # Its open page goes to the sign-in page, which says what happened.
      assert_redirect(on_phone, "/welcome?signed_out=1")
      assert People.authenticate(secret) == nil
      assert redirected_to(get(phone_conn, "/fleet")) == "/welcome?signed_out=1"
      assert {:error, {:redirect, %{to: "/welcome?signed_out=1"}}} = live(phone_conn, "/fleet")

      {:ok, _view, html} = live(build_conn(), "/welcome?signed_out=1")
      assert html =~ "This browser was signed out"
      assert html =~ "signed it out on the People page"
      assert html =~ "Add a device"

      # Someone who was never signed in is not told they were signed out.
      assert redirected_to(get(build_conn(), "/fleet")) == "/welcome"
      {:ok, _view, html} = live(build_conn(), "/welcome")
      refute html =~ "was signed out"
    end

    test "an owner removes a person with every device of theirs; a member cannot; the last owner stays" do
      {owner_conn, owner, _device} = signed_in(unique("Zed"))
      {member_conn, member, _device} = signed_in(unique("Guest"), "member")

      {:ok, as_member, _html} = live(member_conn, "/people/#{owner.id}")
      refute render(as_member) =~ "Remove #{owner.name}"
      render_click(as_member, "remove_person", %{})
      assert People.get(owner.id)

      {:ok, as_owner, _html} = live(owner_conn, "/people/#{member.id}")

      assert render(as_owner) =~ "Remove #{member.name}"
      render_click(as_owner, "remove_person", %{})

      assert People.get(member.id) == nil
      assert People.devices(member.id) == []
      assert redirected_to(get(member_conn, "/fleet")) == "/welcome?signed_out=1"

      # Someone has to be able to let people in.
      for other <- People.list(),
          other.role == "owner",
          other.id != owner.id,
          do: People.remove(other.id)

      assert {:error, text} = People.remove(owner.id)
      assert text =~ "only owner"
    end

    test "signing out removes the device" do
      {conn, person, device} = signed_in(unique("Ray"), "member")
      out = post(conn, "/signout", %{})
      assert redirected_to(out) == "/welcome"
      refute Enum.any?(People.devices(person.id), &(&1.id == device.id))
    end
  end

  test "a browser that cannot open a WebSocket here can follow pages by long polling" do
    # Safari on a phone will not open one to a certificate nobody signed.
    conn = get(build_conn(), "/live/longpoll?vsn=2.0.0")
    assert conn.status in [200, 410]
    assert json_response(conn, conn.status)["status"] in [200, 410]
    assert File.read!("assets/js/app.js") =~ "longPollFallbackMs"
  end

  test "a device is named for what it is" do
    assert {"Loopyard app on iPhone", "phone"} =
             People.describe("Mozilla/5.0 (iPhone; CPU iPhone OS 19_0) LoopyardShell/31")

    assert {"Safari on Mac", "computer"} =
             People.describe(
               "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Version/19.0 Safari/605.1.15"
             )

    assert {"Chrome on Windows PC", "computer"} =
             People.describe("Mozilla/5.0 (Windows NT 10.0) Chrome/140.0 Safari/537.36")

    assert {"A browser on device", "computer"} = People.describe(nil)
  end

  test "each device says how it last reached this Loopyard" do
    {person, mine, secret} =
      Loopyard.TestSession.device("Ways #{System.unique_integer([:positive])}")

    conn = Plug.Test.init_test_session(build_conn(), %{"device" => secret})

    for {from, said} <- [
          {"relay", " · through remote access"},
          {"127.0.0.1", " · on this computer"},
          {"10.0.1.35", " · on your network, 10.0.1.35"},
          {"100.100.1.2", " · over Tailscale, 100.100.1.2"},
          {"203.0.113.9", " · from 203.0.113.9"},
          {nil, ""}
        ] do
      assert LoopyardWeb.PersonLive.where(from) == said
    end

    People.add_device(person, "Mozilla/5.0 (iPhone) LoopyardShell/85", "relay")
    {:ok, _view, html} = live(conn, "/people/me")
    assert html =~ "through remote access"

    # Coming from somewhere new is noted at once, not a minute later.
    People.seen(People.device(mine.id), "relay")
    assert People.device(mine.id).last_ip == "relay"
  end
end
