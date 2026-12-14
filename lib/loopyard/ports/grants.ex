defmodule Loopyard.Ports.Grants do
  @moduledoc """
  How a browser that is not signed in to Loopyard is let in to one
  forwarded port, and nothing else.

  A person signed in to Loopyard is handed a **ticket** for a port: a
  short-lived (`@ticket_ttl`), single-use, HMAC-signed note naming that
  port's registration. The browser brings it to the port itself
  (`https://<host>:<listen>/.loopyard/open?ticket=…`). The door
  (`Loopyard.Ports.Door`) takes it there before anything is forwarded,
  marks it used, and gives the browser a **grant**: a cookie for that port
  only (`cookie_name/1`), signed, carrying the port's registration,
  `issued_at` and `expires_at` (a day by default). The door honours a grant
  only on its own port, and only while the registration it names is the
  port's current one.

  Every registration of a port (`register/1`) is given a random id of its
  own, so a port closed and opened again, even at the same number for a
  different server, honours no grant or ticket given before. Stopping
  sharing (`revoke/1`) gives a port a new id in place.

  A port can also be **open to anyone with the link** (`open_to_anyone/2`),
  until a time: off by default, and it ends by itself.

  Checking is cheap and stateless for anything that does not verify: a
  length check, then an HMAC, before anything is looked up. The only state
  a stranger can cause is bounded: used tickets (only ever ones that
  verified, so minted for a signed-in person) and failure counts per
  network, each table capped and swept.
  """
  use GenServer

  alias Loopyard.People

  @ports __MODULE__.Ports
  @used __MODULE__.Used
  @failures __MODULE__.Failures

  @ticket_ttl 5 * 60
  @grant_ttl 24 * 60 * 60
  @public_ttl 24 * 60 * 60

  # What a stranger may cost: bounded tables, short texts.
  @max_used 10_000
  @max_failures 10_000
  @max_token 1_024

  # Failed attempts from one network in a window, before its connections
  # are closed unread until the window ends.
  @failure_window 60
  @max_failed 60

  @doc "The path a browser brings its ticket to, on the port itself."
  def path, do: "/.loopyard/open"

  @doc "How long a ticket is good for, in seconds."
  def ticket_ttl, do: @ticket_ttl

  @doc "How long a grant is good for, in seconds."
  def grant_ttl, do: Application.get_env(:loopyard, :port_grant_ttl, @grant_ttl)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # --- registrations ---

  @doc """
  A port begins serving at `listen`: it gets a registration id no earlier
  one had, so nothing given for an earlier one is honoured.
  """
  def register(listen) do
    :ets.insert(@ports, {listen, id(), nil})
    :ok
  end

  @doc "The port at `listen` is no longer served: its grants end with it."
  def forget(listen) do
    :ets.delete(@ports, listen)
    told(listen, :all)
  end

  @doc """
  Stop sharing the port at `listen` in browsers: every ticket and grant
  given for it ends, and it is no longer open to anyone. Loopyard's own
  sign-in still opens it.
  """
  def revoke(listen) do
    if :ets.update_element(@ports, listen, [{2, id()}, {3, nil}]), do: told(listen, :all)
    :ok
  end

  @doc "Open the port at `listen` to anyone with its address, for `ttl` seconds."
  def open_to_anyone(listen, ttl \\ @public_ttl) do
    if :ets.update_element(@ports, listen, {3, now() + ttl}),
      do: Loopyard.broadcast("ports", {:ports, :changed})

    :ok
  end

  @doc "Only those given it may open the port at `listen` again."
  def close_to_anyone(listen) do
    if :ets.update_element(@ports, listen, {3, nil}), do: told(listen, :anyone)
    :ok
  end

  @doc "Until when (unix seconds) the port at `listen` is open to anyone, or nil."
  def public_until(listen) do
    case :ets.lookup(@ports, listen) do
      [{_, _, until}] when is_integer(until) -> if until > now(), do: until
      _ -> nil
    end
  end

  @doc "Whether anyone at all may open the port at `listen` now."
  def public?(listen), do: public_until(listen) != nil

  @doc """
  Where a connection let in by a grant or as anyone hears that it is no
  longer let in: `{:revoked, :all}` when the port's sharing was stopped or
  it closed, `{:revoked, :anyone}` when it is no longer open to anyone.
  """
  def topic(listen), do: "port_grants:#{listen}"

  defp told(listen, what) do
    Phoenix.PubSub.broadcast(Loopyard.PubSub, topic(listen), {:revoked, what})
    Loopyard.broadcast("ports", {:ports, :changed})
    :ok
  end

  defp registration(listen) do
    case :ets.lookup(@ports, listen) do
      [{_, reg, _}] -> reg
      _ -> nil
    end
  end

  # --- tickets ---

  @doc """
  A ticket to the port at `listen` for the person `person_id`, which opens
  `to` (a path on the port) once it is taken. Nil if no port is served
  there. Minting keeps nothing: a ticket is only its signature.
  """
  def ticket(listen, person_id, to \\ "/", opts \\ []) do
    with reg when is_binary(reg) <- registration(listen) do
      issued_at = opts[:now] || now()

      seal(:ticket, %{
        "l" => listen,
        "r" => reg,
        "p" => person_id,
        "iat" => issued_at,
        "exp" => issued_at + (opts[:ttl] || @ticket_ttl),
        "n" => id(),
        "to" => path_only(to)
      })
    end
  end

  @doc """
  Take a ticket at the port `listen`. `{:ok, grant, to, expires_at}` once,
  with the cookie's value; otherwise why not: `:forged` for anything that
  does not verify (nothing more is said or kept for it), `:elsewhere` for a
  ticket to another port or an earlier registration, `:expired`, `:used`.
  """
  def redeem(ticket, listen, opts \\ []) do
    now = opts[:now] || now()

    with {:ok, t} <- open(:ticket, ticket),
         {:ok, reg} <- for_here(t, listen),
         :ok <- in_time(t, now),
         :ok <- someone(t),
         :ok <- use_once(t["n"], t["exp"]) do
      expires_at = now + grant_ttl()

      grant =
        seal(:grant, %{
          "l" => listen,
          "r" => reg,
          "p" => t["p"],
          "iat" => now,
          "exp" => expires_at
        })

      {:ok, grant, path_only(t["to"]), expires_at}
    end
  end

  @doc "The cookie that holds a grant to the port at `listen`. Cookies ignore ports; this name does not."
  def cookie_name(listen), do: "_loopyard_port_#{listen}"

  @doc """
  Whether a request's cookies (`Plug.Conn.Cookies.decode/1`) hold a grant
  to the port at `listen` that is still good: signed by this server, for
  this port and its current registration, not expired, and for a person
  who is still here.
  """
  def granted?(jar, listen, opts \\ []), do: grant(jar, listen, opts) != nil

  @doc "Until when (unix seconds) a request's grant to the port at `listen` is good, or nil (`granted?/3`)."
  def grant(jar, listen, opts \\ []) do
    with value when is_binary(value) <- jar[cookie_name(listen)],
         {:ok, g} <- open(:grant, value),
         {:ok, _reg} <- for_here(g, listen),
         :ok <- in_time(g, opts[:now] || now()),
         :ok <- someone(g) do
      g["exp"]
    else
      _ -> nil
    end
  end

  defp for_here(%{"l" => l, "r" => r}, listen) when l == listen and is_binary(r) do
    case registration(listen) do
      ^r -> {:ok, r}
      _ -> {:error, :elsewhere}
    end
  end

  defp for_here(_, _), do: {:error, :elsewhere}

  defp in_time(%{"exp" => exp}, now) when is_integer(exp) and exp > now, do: :ok
  defp in_time(_, _), do: {:error, :expired}

  # Whoever it was given to is still one of this server's people.
  defp someone(%{"p" => id}) when is_binary(id),
    do: if(People.get(id), do: :ok, else: {:error, :elsewhere})

  defp someone(_), do: {:error, :elsewhere}

  # Marked used before it is honoured, atomically: two browsers racing
  # with one ticket, one wins. Kept until it would have expired anyway.
  defp use_once(nonce, exp) when is_binary(nonce) do
    if :ets.info(@used, :size) >= @max_used, do: sweep(@used)

    cond do
      # Full of tickets still good: refuse rather than forget one.
      :ets.info(@used, :size) >= @max_used -> {:error, :used}
      :ets.insert_new(@used, {nonce, exp}) -> :ok
      true -> {:error, :used}
    end
  end

  defp use_once(_, _), do: {:error, :forged}

  defp path_only("/" <> rest = path) when byte_size(path) <= 512 do
    # A path on the port, never another host (`//elsewhere`, `/\elsewhere`).
    if String.starts_with?(rest, ["/", "\\"]) or String.contains?(path, ["\r", "\n"]),
      do: "/",
      else: path
  end

  defp path_only(_), do: "/"

  # --- signing ---

  # `<payload>.<mac>`, both base64url; the key differs by kind, so a ticket
  # is never taken as a grant nor the other way round.
  defp seal(kind, map) do
    payload = map |> Jason.encode!() |> Base.url_encode64(padding: false)
    payload <> "." <> mac(kind, payload)
  end

  defp open(kind, token) when is_binary(token) and byte_size(token) <= @max_token do
    with [payload, given] <- :binary.split(token, "."),
         true <- Plug.Crypto.secure_compare(mac(kind, payload), given),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{} = map} <- Jason.decode(json) do
      {:ok, map}
    else
      _ -> {:error, :forged}
    end
  end

  defp open(_kind, _token), do: {:error, :forged}

  defp mac(kind, payload),
    do: :hmac |> :crypto.mac(:sha256, key(kind), payload) |> Base.url_encode64(padding: false)

  defp key(kind) do
    base = LoopyardWeb.Endpoint.config(:secret_key_base)

    case :persistent_term.get({__MODULE__, kind}, nil) do
      {^base, key} ->
        key

      _ ->
        key = :crypto.mac(:hmac, :sha256, base, "loopyard port #{kind} v1")
        :persistent_term.put({__MODULE__, kind}, {base, key})
        key
    end
  end

  defp id, do: 16 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  defp now, do: System.os_time(:second)

  # --- failures ---

  @doc """
  Whether connections from `address` are being closed unread: it failed
  too often lately. This machine (the relay's visitors arrive from it) is
  never shut out: one stranger at the relay would shut everyone out.
  """
  def blocked?(address) do
    case net(address) do
      nil ->
        false

      net ->
        case :ets.lookup(@failures, net) do
          [{_, count, since}] -> count >= @max_failed and since + @failure_window > now()
          _ -> false
        end
    end
  end

  @doc "A request from `address` brought nothing that let it in."
  def failed(address) do
    with net when net != nil <- net(address) do
      now = now()

      case :ets.lookup(@failures, net) do
        [{_, _count, since}] when since + @failure_window <= now ->
          :ets.insert(@failures, {net, 1, now})

        [_] ->
          :ets.update_counter(@failures, net, {2, 1})

        [] ->
          if :ets.info(@failures, :size) >= @max_failures, do: sweep(@failures)
          # Still full: this one goes uncounted, rather than the table growing.
          if :ets.info(@failures, :size) < @max_failures,
            do: :ets.insert_new(@failures, {net, 1, now})
      end
    end

    :ok
  end

  # One count per IPv4 address, and per /64 for IPv6, where one visitor
  # can have more addresses than any table should hold.
  defp net({127, _, _, _}), do: nil
  defp net({0, 0, 0, 0, 0, 0, 0, 1}), do: nil
  defp net({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, _}), do: nil
  defp net({_, _, _, _} = v4), do: v4
  defp net({a, b, c, d, _, _, _, _}), do: {a, b, c, d}
  defp net(_), do: nil

  # --- the tables, and keeping them small ---

  @impl true
  def init(nil) do
    for table <- [@ports, @used, @failures] do
      :ets.new(table, [
        :named_table,
        :public,
        :set,
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    :timer.send_interval(30_000, :sweep)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep(@used)
    sweep(@failures)
    {:noreply, state}
  end

  defp sweep(@used) do
    now = now()
    :ets.select_delete(@used, [{{:_, :"$1"}, [{:"=<", :"$1", now}], [true]}])
  end

  defp sweep(@failures) do
    old = now() - @failure_window
    :ets.select_delete(@failures, [{{:_, :_, :"$1"}, [{:"=<", :"$1", old}], [true]}])
  end

  @doc false
  # For tests: how many entries the tables a stranger can reach hold.
  def sizes, do: %{used: :ets.info(@used, :size), failures: :ets.info(@failures, :size)}

  @doc false
  # For tests: forget every failure counted and every ticket used.
  def forgive_all do
    :ets.delete_all_objects(@failures)
    :ets.delete_all_objects(@used)
  end

  @doc false
  def limits, do: %{used: @max_used, failures: @max_failures, failed: @max_failed}
end
