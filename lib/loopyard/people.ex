defmodule Loopyard.Person do
  @moduledoc """
  Someone who uses this Loopyard. The id is what everything refers to; the
  name is a label, asked for once and changeable. `role` is `"owner"` (may
  invite and remove people) or `"member"`.
  """
  @derive Jason.Encoder
  defstruct [
    :id,
    :name,
    :role,
    :created_at,
    # The kinds of alert they turned on or off themselves, `%{kind => bool}`
    # (`Loopyard.Alerts.Policy`); a kind not here is as its rule has it.
    alerts: %{}
  ]
end

defmodule Loopyard.Device do
  @moduledoc """
  One browser or app a person is signed in on. It holds a secret the server
  keeps only the hash of; removing the device makes the secret worthless and
  ends whatever it has open.
  """
  @derive Jason.Encoder
  defstruct [
    :id,
    :person_id,
    :name,
    :kind,
    :token_hash,
    :created_at,
    :last_seen_at,
    :last_ip,
    # The Loopyard app's own name for the copy of it on one device, so the
    # app at another address is the same device here, not a second one.
    :install,
    # Where alerts to it are sent and the key only it opens them with, once
    # its person let the app show them: `%{"token", "key", "env"}`
    # (`Loopyard.Alerts.Push`).
    :push,
    # The app's sessions at its other addresses (one at home, one through
    # the relay), each signed in by its pass: hashes, newest first. Signing
    # in at one address leaves the others signed in.
    sessions: []
  ]
end

defmodule Loopyard.People do
  @moduledoc """
  Who may use this Loopyard, and from which devices.

  There are no user names and no passwords. A person is the devices they
  are signed in on. A device gets in once, by a link that works once
  (`Loopyard.Links`) or by being allowed from a device already signed in
  (`Loopyard.Pairing`), and from then on shows a secret only it holds.

  The first person is made with the link the server prints when it starts
  with nobody in it, or with `loopyard open` or `loopyard server link`, run on the server's own
  machine: being able to run a command there is what makes someone the
  owner. Nothing is granted for being on the same network or the same
  machine.
  """

  alias Loopyard.{Device, Person, Store}

  @topic "people"
  @touch_ms 60_000

  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "Everyone, oldest first."
  def list, do: Store.all(Person)
  def get(id) when is_binary(id), do: Store.get(Person, id)
  def get(_), do: nil

  @doc "Whether anyone has been set up yet."
  def any?, do: list() != []

  def owner?(%Person{role: "owner"}), do: true
  def owner?(_), do: false

  @doc """
  Add a person. Names are kept apart, since a name is how people here tell
  each other apart: `{:error, text}` for an empty one or one already taken.
  Nothing is found or kept by a name, though: everything refers to the id,
  so one person taking a name another gave up takes nothing else of theirs.
  """
  def create(name, role) when role in ["owner", "member"] do
    # One at a time: two people asking for one name at the same moment do
    # not both get it.
    naming(fn ->
      with {:ok, name} <- name(name, nil) do
        person = %Person{
          id: Loopyard.new_id(),
          name: name,
          role: role,
          created_at: Loopyard.now()
        }

        {:ok, changed(Store.put(person))}
      end
    end)
  end

  defp naming(fun), do: :global.trans({{__MODULE__, :names}, self()}, fun, [node()])

  @doc "Whether `name` could be a new person's: `:ok` or `{:error, text}`."
  def name_free(text) do
    with {:ok, _name} <- name(text, nil), do: :ok
  end

  @doc "Turn a kind of alert on or off for someone (`Loopyard.Alerts.Policy`)."
  def choose_alert(id, kind, on?) when is_binary(kind) and is_boolean(on?) do
    case Store.update(Person, id, &%{&1 | alerts: Map.put(&1.alerts || %{}, kind, on?)}) do
      nil -> {:error, "There is no such person."}
      person -> {:ok, changed(person)}
    end
  end

  @doc "Change what a person is called."
  def rename(id, name) do
    naming(fn ->
      with %Person{} <- get(id),
           {:ok, name} <- name(name, id),
           %Person{} = person <- Store.update(Person, id, &%{&1 | name: name}) do
        {:ok, changed(person)}
      else
        nil -> {:error, "There is no such person."}
        error -> error
      end
    end)
  end

  defp name(text, own_id) do
    name = text |> to_string() |> String.split() |> Enum.join(" ") |> String.slice(0, 40)
    key = String.downcase(name)

    cond do
      name == "" ->
        {:error, "Say what to call you."}

      Enum.any?(list(), &(&1.id != own_id and String.downcase(&1.name) == key)) ->
        {:error, "Someone here is already called #{name}. Choose another name."}

      true ->
        {:ok, name}
    end
  end

  @doc """
  Remove a person and every device of theirs, ending what they have open.
  The last owner cannot be removed: nobody could then let anyone in.
  """
  def remove(id) do
    case get(id) do
      nil ->
        {:error, "There is no such person."}

      %Person{role: "owner"} = person ->
        if Enum.count(list(), &owner?/1) > 1,
          do: drop(person),
          else: {:error, "The only owner cannot be removed."}

      person ->
        drop(person)
    end
  end

  @doc """
  Take back a person made a moment ago, whose link turned out to be spent
  before it could be used for them. Not for removing someone: `remove/1`.
  """
  def discard(%Person{} = person), do: drop(person)

  defp drop(person) do
    for device <- devices(person.id), do: remove_device(device.id, "person-removed")
    Store.delete(Person, person.id)
    changed(:ok)
  end

  # --- devices ---

  @doc "A person's devices, oldest first."
  def devices(person_id), do: Enum.filter(Store.all(Device), &(&1.person_id == person_id))

  def device(id) when is_binary(id), do: Store.get(Device, id)
  def device(_), do: nil

  @doc """
  Sign a device in as `person`. Returns the device and its secret, which is
  given to the device once and is not kept here.
  """
  def add_device(%Person{} = person, user_agent, ip) do
    secret = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    {name, kind} = describe(user_agent)

    device = %Device{
      id: Loopyard.new_id(),
      person_id: person.id,
      name: name,
      kind: kind,
      token_hash: hash(secret),
      created_at: Loopyard.now(),
      last_seen_at: Loopyard.now(),
      last_ip: address(ip)
    }

    Loopyard.SignInLog.note("device-allowed",
      device: device.id,
      name: name,
      person: person.id,
      from: device.last_ip
    )

    {changed(Store.put(device)), secret}
  end

  @doc "Who a device's secret belongs to: `{person, device}` or nil."
  def authenticate(secret) when is_binary(secret) and byte_size(secret) > 20 do
    hashed = hash(secret)

    with %Device{} = device <- Enum.find(Store.all(Device), &holds?(&1, hashed)),
         %Person{} = person <- get(device.person_id) do
      {person, device}
    else
      _ -> nil
    end
  end

  def authenticate(_), do: nil

  defp holds?(device, hashed) do
    Enum.any?([device.token_hash | device.sessions || []], fn held ->
      is_binary(held) and Plug.Crypto.secure_compare(held, hashed)
    end)
  end

  # Sessions a device keeps at once: enough for every address it is reached
  # at and every window and pane it has open there.
  # Every address and pane the app signs in at holds one: enough that a
  # phone moving between home, the relay and several panes never pushes
  # out a session still in use.
  @most_sessions 32

  @doc """
  Note that a device was just here, and from where: an address, or
  `"relay"` through the relay. Written at most once a minute, and at once
  when it comes from somewhere new.
  """
  def seen(%Device{} = device, ip) do
    now = Loopyard.now()
    from = address(ip)

    # Written to the device as it stands now, not as it was read: one that
    # was signed out a moment ago stays signed out.
    if now - (device.last_seen_at || 0) > @touch_ms or from != device.last_ip,
      do: Store.update(Device, device.id, &%{&1 | last_seen_at: now, last_ip: from})

    :ok
  end

  @doc """
  Where alerts to a device go from now on (`Loopyard.Alerts.Push.address/1`),
  or nil for nowhere. An address is one copy of the app: whoever had it
  before (someone else signed in on that phone) has it no longer.
  """
  def push_to(id, address) do
    if address do
      for %{push: %{"token" => token}, id: other} <- Store.all(Device),
          token == address["token"] and other != id,
          do: Store.update(Device, other, &%{&1 | push: nil})
    end

    case Store.update(Device, id, &%{&1 | push: address}) do
      nil -> :error
      device -> {:ok, changed(device)}
    end
  end

  def rename_device(id, name) do
    with name when name != "" <- name |> to_string() |> String.trim() |> String.slice(0, 40),
         %Device{} = device <- Store.update(Device, id, &%{&1 | name: name}) do
      {:ok, changed(device)}
    else
      _ -> :error
    end
  end

  @doc """
  Sign a device out for good. Whatever it has open is closed at once, and
  the pass of the copy of the app it was is taken back with it, so it has
  no way back in. A pass is only ever given to a device as the copy it is
  recorded as (`LoopyardWeb.Pass`), so that is every pass it could hold.
  The person's other devices keep theirs: removing an old browser at home
  must not sign out the phone that is away, with nobody there to let it
  back in.
  """
  def remove_device(id, why \\ "removed") do
    if device = device(id) do
      Loopyard.SignInLog.note("device-" <> why,
        device: id,
        name: device.name,
        install: device.install
      )

      Store.delete(Device, id)
      LoopyardWeb.Endpoint.broadcast(socket_id(id), "disconnect", %{})
      changed(:ok)
    else
      :ok
    end
  end

  # --- passes: how the app signs in again by itself ---

  @doc """
  The pass of the copy of the app that `device` is: worked out, never
  stored, from this Loopyard's secret, the device and the copy. So it is
  the same pass every time it is given, at every address and from every
  request at once: there is no older one for the app to be left holding,
  and nothing to go stale. It stops opening anything when the device is
  removed (allowing that copy again makes another device, and another
  pass) or when the secret is.
  """
  def pass_for(%Device{id: id, install: install}) when is_binary(install) do
    :hmac
    |> :crypto.mac(:sha256, pass_key(), "loopyard pass|" <> id <> "|" <> install)
    |> Base.url_encode64(padding: false)
  end

  # What a pass is worked out with: it comes from the server's key
  # (`Loopyard.ServerKey.secret/1`). The app keeps its pass under that key,
  # so the two are good together or not at all, and nothing else (the
  # signing secret, a store moved elsewhere) can make a pass worthless.
  defp pass_key do
    pin = Loopyard.ServerKey.pin()

    case :persistent_term.get({__MODULE__, :pass_key}, nil) do
      {^pin, key} ->
        key

      _ ->
        key =
          Loopyard.ServerKey.secret("app pass") ||
            raise "the server's key could not be read, so no pass can be worked out"

        :persistent_term.put({__MODULE__, :pass_key}, {pin, key})
        key
    end
  end

  @doc """
  The device a pass signs in, when the copy of the app called `install`
  shows it, or nil. A pass is for one copy of the app, the one it was
  given to: shown by any other it is worth nothing, wherever that copy got
  it (the same person's other device included). So every device is let in
  once, by someone pressing Allow, and removing a device takes back its
  pass.
  """
  def device_of_pass(token, install)
      when is_binary(token) and byte_size(token) > 20 and is_binary(install) do
    if install?(install) do
      Device
      |> Store.all()
      |> Enum.filter(&(&1.install == install))
      |> Enum.find(&Plug.Crypto.secure_compare(pass_for(&1), token))
    end
  end

  def device_of_pass(_, _), do: nil

  @doc "Whose pass this is when the copy of the app called `install` shows it, or nil."
  def pass_of(token, install) do
    with %Device{person_id: id} <- device_of_pass(token, install), do: get(id)
  end

  @doc "Note which copy of the app a signed-in device is."
  def installed(%Device{install: nil} = device, install) when is_binary(install) do
    if install?(install) do
      Loopyard.SignInLog.note("device-is-app", device: device.id, install: install)
      Store.update(Device, device.id, &%{&1 | install: install})
    end

    :ok
  end

  # A signed-in app that says it is another copy than the one recorded:
  # the app made itself a new name (an update that lost the old one, the
  # phone set up again from a backup). Its session is what says it is
  # this device, and a session never leaves the device, so the device is
  # recorded as the copy it now is. Its old pass then opens nothing and it
  # is given the new one: still one device, one copy, one pass. Without
  # this it would be given no pass, quietly, and be locked out at the next
  # address it came by. Not when another device is already that copy.
  def installed(%Device{install: was} = device, install)
      when is_binary(was) and is_binary(install) and was != install do
    if install?(install) and not allowed_install?(install) do
      Loopyard.SignInLog.note("device-recopied", device: device.id, was: was, install: install)
      Store.update(Device, device.id, &%{&1 | install: install})
    end

    :ok
  end

  def installed(_device, _install), do: :ok

  @doc """
  Sign the app in with its pass: `{:ok, secret}` for a new session of a
  device already here. Only the copy of the app the pass was given to
  (`pass_of/2`), and only as the device it was allowed as: a pass never
  makes a device. One that was removed stays out, and a copy of the app
  nobody allowed shows its code and waits like anything else. Each
  address gets a session of its own, and the device stays one device.
  """
  def enter(token, install) do
    case device_of_pass(token, install) do
      nil ->
        :error

      device ->
        # A session of its own for this address. The ones it has at its
        # other addresses, and in its other panes, keep working: the app
        # comes back to one after a restart or a change of network, and
        # several panes sign in at the same moment.
        secret = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

        # Written to the device as it is now: one removed a moment ago
        # stays removed, and lets nobody in.
        updated =
          Store.update(Device, device.id, fn device ->
            %{
              device
              | sessions: Enum.take([hash(secret) | device.sessions || []], @most_sessions)
            }
          end)

        if updated, do: {:ok, secret}, else: :error
    end
  end

  @doc "Whether a device is allowed here as the copy of the app called `install`."
  def allowed_install?(install),
    do: install?(install) and Enum.any?(Store.all(Device), &(&1.install == install))

  @doc "Whether `install` is a name a copy of the app could give itself."
  def install?(install), do: is_binary(install) and install =~ ~r/\A[A-Za-z0-9-]{16,64}\z/

  @doc "The name a device's live connections go by, so they can be closed together."
  def socket_id(device_id), do: "device:" <> device_id

  @doc """
  What to call a device, and its kind, from what its browser says of
  itself: `{"Safari on iPhone", "phone"}`. A guess to tell devices apart by;
  the person can rename it.
  """
  def describe(user_agent) do
    ua = to_string(user_agent)

    {what, kind} =
      cond do
        ua =~ "iPhone" -> {"iPhone", "phone"}
        ua =~ "iPad" -> {"iPad", "tablet"}
        ua =~ "Android" and ua =~ "Mobile" -> {"Android phone", "phone"}
        ua =~ "Android" -> {"Android tablet", "tablet"}
        ua =~ "Macintosh" or ua =~ "Mac OS X" -> {"Mac", "computer"}
        ua =~ "Windows" -> {"Windows PC", "computer"}
        ua =~ "Linux" or ua =~ "X11" -> {"Linux computer", "computer"}
        true -> {"device", "computer"}
      end

    with_what =
      cond do
        ua =~ "LoopyardShell" -> "Loopyard app"
        ua =~ "Edg/" -> "Edge"
        ua =~ "Firefox/" -> "Firefox"
        ua =~ "Chrome/" or ua =~ "CriOS/" -> "Chrome"
        ua =~ "Safari/" -> "Safari"
        ua =~ "curl/" -> "curl"
        true -> "A browser"
      end

    {"#{with_what} on #{what}", kind}
  end

  defp address(ip) when is_tuple(ip), do: ip |> :inet.ntoa() |> to_string()
  defp address(ip) when is_binary(ip), do: ip
  defp address(_), do: nil

  defp hash(secret), do: :sha256 |> :crypto.hash(secret) |> Base.encode16(case: :lower)

  defp changed(result) do
    Loopyard.broadcast(@topic, {:people, :changed})
    result
  end
end
