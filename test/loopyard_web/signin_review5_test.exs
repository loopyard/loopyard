defmodule LoopyardWeb.SigninReview5Test do
  @moduledoc """
  From a fifth review of signing in: a request asked while an earlier page
  of the same device lingers, an Allow kept that hides a later request, and
  Add a device forgetting a browser's card when its own page reconnects.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Pairing, TestSession}

  @endpoint LoopyardWeb.Endpoint

  defp unique(name), do: "#{name} #{System.unique_integer([:positive])}"
  defp page, do: spawn(fn -> Process.sleep(:infinity) end)
  defp info, do: %{name: "iPhone", kind: "phone", ip: "192.168.1.9", via: nil}

  defp ticket, do: Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

  test "a request made while the device's earlier page lingers can be resumed by its own page" do
    t = ticket()
    old = page()
    {:ok, _old_digits} = Pairing.request(old, info(), t, "page-1")

    # The phone reloaded the tab; the old socket is half-open, its process alive.
    new = page()
    {:ok, digits} = Pairing.request(new, info(), t, "page-2")

    # The new page's connection drops and comes back, same page id.
    Process.exit(new, :kill)
    Process.sleep(50)
    back = page()

    assert {:waiting, ^digits, _} = Pairing.resume(t, "page-2", back),
           "the second request was made without the ticket: its own page coming back cannot find it"
  end

  test "an Allow kept for a page that already got it does not hide the device's next request" do
    {person, _device, _secret} = TestSession.device(unique("Ana"), "owner")
    t = ticket()
    first = page()
    {:ok, d1} = Pairing.request(first, info(), t, "page-1")
    :ok = Pairing.allow(d1, person)

    # Signing in did not finish (offline at the POST); the device asks again.
    Process.exit(first, :kill)
    second = page()
    {:ok, d2} = Pairing.request(second, info(), t, "page-2")
    Process.exit(second, :kill)
    Process.sleep(50)

    assert {:waiting, ^d2, _} = Pairing.resume(t, "page-2", page()),
           "the stashed Allow for page-1 shadows page-2's waiting request for a minute"
  end

  test "Add a device keeps a browser's card when its own page reconnects" do
    Process.flag(:trap_exit, true)
    {_person, _device, secret} = TestSession.device(unique("Ana"), "owner")
    owner = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
    {:ok, add, _} = live(owner, "/devices/new?with=browser")
    [_, code] = Regex.run(~r"/join/([\w-]{40,})", add |> element("#made-qr") |> render())

    {:ok, _device_page, html} = live(get(build_conn(), "/welcome?ask=#{code}"))
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    assert render(add) =~ shown

    # The owner's phone locked: its Add a device page mounts again.
    {:ok, _add_again, html} = live(owner, "/devices/new?with=browser")

    assert html =~ shown,
           "the browser still waiting (its page says 'shows up on Add a device') is no longer listed"
  end
end
