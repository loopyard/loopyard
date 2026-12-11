defmodule Loopyard.TestSession do
  @moduledoc """
  For tests that open pages: a person and a device of theirs, and a
  connection that carries the device's session as a browser would.
  """

  alias Loopyard.People

  @doc "The person called `name` (made if not there yet), as `{person, device, secret}` with a new device."
  def device(name \\ "Pat", role \\ "owner") do
    person =
      Enum.find(People.list(), &(&1.name == name)) ||
        elem(People.create(name, role), 1)

    {device, secret} =
      People.add_device(person, "Mozilla/5.0 (Macintosh) Safari/605", {127, 0, 0, 1})

    {person, device, secret}
  end

  @doc "A connection signed in as `name`."
  def conn(conn, name \\ "Pat", role \\ "owner") do
    {_person, _device, secret} = device(name, role)
    Plug.Test.init_test_session(conn, %{"device" => secret})
  end
end
