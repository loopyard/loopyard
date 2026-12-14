defmodule Loopyard.Remote do
  @moduledoc """
  Being reached from anywhere, through a relay that cannot read what passes
  (`packages/relay`).

  This server dials out to the relay, proves it holds its key
  (`Loopyard.ServerKey`) and is given a name there. A visitor who asks the
  relay for that name is carried here still sealed: the TLS session is
  between the visitor and this server's own key, on a listener kept for
  this on loopback. So a phone or a runner that knows this server by its key
  can reach it from any network through the relay, and is as sure of it as
  on the LAN; and nothing has to be opened on a router, since both ends dial
  out.

  The relay is trusted with nothing. It learns the name, when, from where
  and how much. It cannot read or change what is said, and a relay (or
  anyone who takes it over) that answered for this server itself would show
  a different key and be refused.

  A browser will not open a name whose certificate no authority signed,
  and this server's is its own. So browsers are not carried, unless the
  owner turns browser access on: then this server asks a certificate
  authority for a certificate for the same key (`Loopyard.Acme`) and shows
  that one through the relay. The relay still reads nothing, and the pin
  is the same, so the app notices no difference. What changes is that a
  browser now trusts the name on the word of the authority and of whoever
  holds the name's domain, and that the door is open to browsers anywhere.

  Everything that arrives this way arrives from loopback. Nothing here or
  anywhere else may take "it came from this machine" to mean "it is the
  owner": the front door is the same for it as for the network.
  """
  use GenServer
  import Bitwise

  alias Loopyard.{ServerKey, Settings}

  # The gateway a server uses unless told another: where its tunnel port is,
  # and the key it must show.
  @gateway "loopyard.link:4444"
  # Where the gateway was before; a server set to it moves by itself.
  @gateway_key "sha256//yDfTGW7TXFszhqLmj0ByZKqgGTDCoqqVbaM6p/igVp0="
  @topic "remote"

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def subscribe, do: Loopyard.subscribe(@topic)

  @doc """
  The gateway used unless another is named: `%{relay: "host:port", key:,
  shop:}`. The shop is where a place on it is paid for and checked.
  """
  def gateway,
    do:
      Application.get_env(:loopyard, :gateway, %{
        relay: @gateway,
        key: @gateway_key,
        shop: "https://loopyard.ai"
      })

  @doc """
  What a place on Loopyard's relay is sold as in the App Store: five slots,
  each a subscription group of its own with a monthly and a yearly product,
  so that one Apple Account can pay for up to five servers (Apple allows
  one subscription a group). `[{slot, [monthly, yearly]}]`. The shop knows
  the same ones.
  """
  def slots do
    for slot <- 1..5 do
      base = if slot == 1, do: "ai.loopyard.app.remote", else: "ai.loopyard.app.remote#{slot}"
      {slot, [base <> ".monthly", base <> ".yearly"]}
    end
  end

  @doc "Every product id sold for remote access: the app is asked about these."
  def products, do: Enum.flat_map(slots(), &elem(&1, 1))

  @doc "The slot a product id is in, 1 to 5, or nil when it is not one of ours."
  def slot(id), do: Enum.find_value(slots(), fn {slot, ids} -> id in ids && slot end)

  @doc """
  The token a purchase carries for a server (Apple's appAccountToken): a
  version 4 UUID made from the server's pin, so that the shop, which makes
  the same one, knows a subscription was bought for this server. Not a
  secret: it says only which server.
  """
  def account(pin \\ ServerKey.pin()) do
    <<head::binary-6, b6, b7, b8, tail::binary-7, _::binary>> =
      :crypto.hash(:sha256, "loopyard remote access|" <> pin)

    hex =
      Base.encode16(
        <<head::binary, (b6 &&& 0x0F) ||| 0x40, b7, (b8 &&& 0x3F) ||| 0x80, tail::binary>>,
        case: :lower
      )

    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12>> = hex
    Enum.join([a, b, c, d, e], "-")
  end

  @doc "Whether `config` (as `config/0` gives it) is Loopyard's own relay, the one that is sold."
  def gateway?(nil), do: false

  def gateway?(config) do
    {host, port} = config[:relay]
    own = gateway()
    "#{host}:#{port}" == own.relay and config[:relay_key] in [nil, own.key]
  end

  @doc "`%{up:, origin:, error:}`, or nil when this server uses no relay."
  def status do
    if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :status), else: nil
  end

  @doc """
  What it is set to use: `[relay: {host, port}, name:, relay_key:]`, or nil
  when off.
  """
  def config do
    if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :config), else: nil
  end

  @doc "The address this server is reached at through the relay, when attached."
  def origin do
    case status() do
      %{up: true, origin: origin} -> origin
      _ -> nil
    end
  end

  @doc """
  Browser access: `%{on:, state: :off | :asking | :ready | :failed, error:,
  until:, name:}`. Ready is a signed certificate being shown through the relay.
  """
  def browser do
    if Process.whereis(__MODULE__),
      do: GenServer.call(__MODULE__, :browser),
      else: %{on: false, state: :off, error: nil, until: nil, name: nil}
  end

  @doc "Whether browsers are carried now: on, and a signed certificate is being shown."
  def browsers?, do: :persistent_term.get({__MODULE__, :browsers}, false)

  @doc """
  Ask for a signed certificate and carry browsers once it is here. `name`
  is the name to ask for when it is not the one the relay gave: another the
  relay also answers to, while this is being tried out.
  """
  def browser_on(name \\ nil), do: GenServer.call(__MODULE__, {:browser, true, name})

  @doc "Stop carrying browsers, and show this server's own certificate again."
  def browser_off, do: GenServer.call(__MODULE__, {:browser, false})

  @doc """
  The ports the relay carries to this server's forwarded ports, at this
  server's name there: a range, or nil when it carries none. The relay
  says so each time this server attaches.
  """
  def ports, do: :persistent_term.get({__MODULE__, :ports}, nil)

  @doc """
  The certificate shown to visitors the relay carries: the signed one
  while browsers are let in, otherwise this server's own. Both are for the
  same key.
  """
  def certfile, do: :persistent_term.get({__MODULE__, :certfile}, nil) || ServerKey.certfile()

  @doc "This server's name at the relay, while the relay is used; else nil."
  def host, do: :persistent_term.get({__MODULE__, :host}, nil)

  @doc "Whether `host` is this server's name at the relay."
  def relayed?(host) when is_binary(host) do
    # Kept where any request can read it without waiting on this process,
    # and kept while the relay is being used at all: a moment's drop of the
    # link to the relay does not make its address an ordinary one.
    case :persistent_term.get({__MODULE__, :host}, nil) do
      nil -> false
      # Never a name that means this machine, whatever was filed.
      name -> relay_name?(name) and name == host |> String.downcase() |> String.trim_trailing(".")
    end
  end

  def relayed?(_host), do: false

  # A name a relay can give: a host name with a dot in it that is not
  # this machine's own, a loopback name or an address.
  defp relay_name?(host) do
    host = String.downcase(host)

    String.contains?(host, ".") and not String.ends_with?(host, [".localhost", ".local"]) and
      match?({:error, _}, :inet.parse_address(String.to_charlist(host))) and
      not Loopyard.Connect.loopback?("https://" <> host) and
      host != String.downcase(to_string(elem(:inet.gethostname(), 1)))
  end

  @doc """
  Attach to a relay from now on, and after every restart. `relay` is
  "host:port", `key` the relay's key or nil for one with a signed
  certificate. `{:error, text}` when the words are not an address and a
  name.
  """
  def turn_on(relay, name \\ "", key \\ nil) do
    key = if key in [nil, ""], do: nil, else: String.trim(key)

    case Loopyard.CLI.relay(relay: String.trim(relay), relay_name: String.trim(name)) do
      {:ok, config} ->
        config = Keyword.put(config, :relay_key, key)
        GenServer.call(__MODULE__, {:on, config}, 15_000)

      :error ->
        {:error,
         if(String.trim(name) == "" or Relay.Protocol.label?(String.trim(name)),
           do: "A relay's address is a name and a port, such as relay.example.com:4444.",
           else: "A name is lower-case letters, digits and hyphens, such as studio."
         )}
    end
  end

  @doc """
  Hand every subscription the App Store says this customer has (among
  `products/0`, as the app gave them to the page: what Apple signed) to
  Loopyard's shop, with this server's pin, and say what it answered. The
  shop decides everything: it gives this server a place with a subscription
  that already pays for it, or one that is free and was bought for it
  (`account/1`), or the one `move` names, taken from another server.

  `{:ok, %{place: %{product:, until:} | nil, subscriptions: [%{product:,
  state: :here | :free | :elsewhere | :ended | :refused, until:, reason:}]}}`,
  times in milliseconds; or `{:error, text}`, the shop's own sentence or
  that it could not be reached.

  Only the place is kept (`place/0`), for the page to show between visits
  and where there is no store; receipts are never kept.
  """
  def subscribed(receipts, move \\ nil)

  def subscribed(receipts, move) when is_list(receipts) and length(receipts) <= 10 do
    cond do
      not Enum.all?(receipts, &(is_binary(&1) and byte_size(&1) in 100..20_000)) ->
        {:error, "That is not a receipt."}

      move != nil and slot(move) == nil ->
        {:error, "That is not a subscription for remote access."}

      true ->
        with %{shop: shop} when is_binary(shop) <- gateway(),
             {:ok, said} <- claim(shop, receipts, move) do
          Settings.put(
            "remote_place",
            said.place && %{"product" => said.place.product, "until" => said.place.until}
          )

          if said.place && Process.whereis(__MODULE__),
            do: GenServer.call(__MODULE__, :again, 15_000)

          {:ok, said}
        else
          {:error, text} -> {:error, text}
          _ -> {:error, "This relay is not one a subscription is for."}
        end
    end
  end

  def subscribed(_receipts, _move), do: {:error, "That is not a receipt."}

  @doc """
  This server's place on Loopyard's relay as the shop last said it,
  `%{product:, until:}` (milliseconds), or nil. For showing only: the relay
  is what lets it in.
  """
  def place do
    case Settings.get("remote_place") do
      %{"product" => product, "until" => until} -> %{product: product, until: until}
      _ -> nil
    end
  end

  @again "It is tried again when this page is opened."

  defp claim(shop, receipts, move) do
    asked = %{pin: ServerKey.pin(), receipts: receipts}
    body = Jason.encode!(if move, do: Map.put(asked, :move, move), else: asked)
    url = String.to_charlist(shop <> "/commerce/apple/receipts")

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           :post,
           {url, [], ~c"application/json", body},
           [timeout: 30_000, connect_timeout: 10_000, ssl: ssl],
           body_format: :binary
         ) do
      {:ok, {{_, 200, _}, _, body}} ->
        with {:ok, %{"subscriptions" => list} = answer} when is_list(list) <- Jason.decode(body) do
          {:ok, %{place: placed(answer["place"]), subscriptions: Enum.flat_map(list, &held/1)}}
        else
          _ -> {:error, "Loopyard's answer could not be read. " <> @again}
        end

      # Not accepted (422), or too many tries (429), with the reason.
      {:ok, {{_, refused, _}, _, body}} when refused in [422, 429] ->
        text =
          case Jason.decode(body) do
            {:ok, %{"error" => text}} when is_binary(text) -> text
            _ -> "The App Store's receipt was not accepted."
          end

        {:error, if(refused == 429, do: text <> " " <> @again, else: text)}

      _ ->
        {:error, "Loopyard could not be reached to check the subscription. " <> @again}
    end
  end

  defp placed(%{"product" => product, "until" => until}) when is_integer(until) do
    if slot(product), do: %{product: product, until: until}
  end

  defp placed(_), do: nil

  @states %{
    "here" => :here,
    "free" => :free,
    "elsewhere" => :elsewhere,
    "ended" => :ended,
    "refused" => :refused
  }

  # One the shop said of, when it is one of ours in a state this knows.
  defp held(%{"product" => product, "state" => state} = held) do
    with slot when slot != nil <- slot(product), {:ok, state} <- Map.fetch(@states, state) do
      [
        %{
          product: product,
          state: state,
          until: if(is_integer(held["until"]), do: held["until"]),
          reason: if(is_binary(held["reason"]), do: held["reason"])
        }
      ]
    else
      _ -> []
    end
  end

  defp held(_), do: []

  @doc "Leave the relay, and stay off it after a restart."
  def turn_off, do: GenServer.call(__MODULE__, :off, 15_000)

  # What the command line asked for wins over what was saved, and is not
  # saved: the next start without the flags goes back to the saved choice.
  @impl true
  def init(opts) do
    config =
      if opts[:relay],
        do: Keyword.take(opts, [:relay, :name, :relay_key]),
        else: saved()

    Process.send_after(self(), :renew, :timer.minutes(5))

    {:ok,
     attach(
       %{config: nil, listener: nil, client: nil, status: nil, asking: nil, failed: nil},
       config
     )}
  end

  defp saved do
    with %{"relay" => relay} = map <- Settings.get("remote"),
         {:ok, config} <- Loopyard.CLI.relay(relay: relay, relay_name: map["name"]) do
      Keyword.put(config, :relay_key, map["key"])
    else
      _ -> nil
    end
  end

  defp attach(state, nil), do: state

  defp attach(state, config) do
    # A certificate that says nothing of this machine: anyone who knows the
    # relay's name for it can read the one shown there.
    {certfile, cert} = ServerKey.remote_cert!()

    # With browser access on and a signed certificate for the same key in
    # hand, that is what visitors are shown. The relay is still told of
    # this server by the plain one.
    shown = if(browser_wanted?(), do: signed(), else: nil)
    :persistent_term.put({__MODULE__, :browsers}, shown != nil)
    certfile = if(shown, do: shown.file, else: certfile)
    :persistent_term.put({__MODULE__, :certfile}, certfile)

    # The listener visitors' sealed connections are handed to. Loopback, a
    # port of the system's choosing, TLS with this server's own key. HTTP/1.1
    # only, as on the network (`Loopyard.Application.listeners/2`).
    {:ok, listener} =
      Bandit.start_link(
        plug: LoopyardWeb.Relayed,
        scheme: :https,
        ip: {127, 0, 0, 1},
        port: 0,
        certfile: certfile,
        keyfile: ServerKey.keyfile(),
        cipher_suite: :strong,
        http_2_options: [enabled: false],
        startup_log: false
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)

    [{:ECPrivateKey, _, _} = entry] =
      ServerKey.keyfile() |> File.read!() |> :public_key.pem_decode()

    {:ok, client} =
      Relay.Client.start_link(
        process_name: Loopyard.Remote.Client,
        relay: Keyword.fetch!(config, :relay),
        relay_pin: config[:relay_key],
        name: Keyword.fetch!(config, :name),
        key: :public_key.pem_entry_decode(entry),
        cert: cert,
        target: {{127, 0, 0, 1}, port},
        proof_target: fn -> :persistent_term.get({__MODULE__, :proving}, nil) end,
        # A forwarded port asked for by its name at the relay.
        sealed_port_target: &Loopyard.Ports.entrance/1,
        notify: self()
      )

    %{
      state
      | config: config,
        listener: listener,
        client: client,
        status: %{up: false, origin: nil, error: nil}
    }
  end

  defp detach(%{client: nil} = state), do: state

  defp detach(state) do
    GenServer.stop(state.client)
    Supervisor.stop(state.listener)
    :persistent_term.erase({__MODULE__, :host})
    :persistent_term.put({__MODULE__, :browsers}, false)
    %{state | config: nil, listener: nil, client: nil, status: nil}
  end

  @impl true
  def handle_call(:status, _from, state), do: {:reply, state.status, state}
  def handle_call(:config, _from, state), do: {:reply, state.config, state}

  def handle_call(:browser, _from, state) do
    signed = signed()

    name =
      case names(state) do
        [name | _] -> name
        _ -> nil
      end

    reply =
      cond do
        not browser_wanted?() -> %{on: false, state: :off, error: nil, until: nil}
        state.asking -> %{on: true, state: :asking, error: nil, until: nil}
        browsers?() -> %{on: true, state: :ready, error: nil, until: signed && signed.until}
        true -> %{on: true, state: :failed, error: state.failed, until: nil}
      end

    {:reply, Map.put(reply, :name, name), state}
  end

  def handle_call({:browser, true, name}, _from, %{config: config} = state) when config != nil do
    name = if is_binary(name) and String.trim(name) != "", do: String.trim(name)

    Settings.put(
      "remote",
      Map.merge(Settings.get("remote") || %{}, %{"browser" => true, "browser_name" => name})
    )

    state = ask(%{state | failed: nil})
    Loopyard.broadcast(@topic, :remote)
    {:reply, :ok, state}
  end

  def handle_call({:browser, true, _name}, _from, state),
    do: {:reply, {:error, "Turn remote access on first."}, state}

  def handle_call({:browser, false}, _from, state) do
    Settings.put("remote", Map.put(Settings.get("remote") || %{}, "browser", false))
    File.rm(signed_file())
    state = %{state | failed: nil}
    state = if state.config, do: state |> detach() |> attach(state.config), else: state
    Loopyard.broadcast(@topic, :remote)
    {:reply, :ok, state}
  end

  def handle_call({:on, config}, _from, state) do
    {host, port} = config[:relay]

    Settings.put("remote", %{
      "relay" => "#{host}:#{port}",
      "name" => config[:name],
      "key" => config[:relay_key],
      "browser" => browser_wanted?(),
      "browser_name" => (Settings.get("remote") || %{})["browser_name"]
    })

    state = state |> detach() |> attach(config)
    Loopyard.broadcast(@topic, :remote)
    {:reply, :ok, state}
  end

  # Something changed at the relay in this server's favour: not attached,
  # it tries again now, not at its next turn.
  def handle_call(:again, _from, state) do
    state =
      case state do
        %{config: config, status: %{up: false}} when config != nil ->
          state |> detach() |> attach(config)

        _ ->
          state
      end

    Loopyard.broadcast(@topic, :remote)
    {:reply, :ok, state}
  end

  def handle_call(:off, _from, state) do
    Settings.put("remote", nil)
    state = detach(state)
    Loopyard.broadcast(@topic, :remote)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info({:relay, status}, %{client: client} = state) when client != nil do
    with origin when is_binary(origin) <- status[:origin],
         %URI{host: host} when is_binary(host) <- URI.parse(origin),
         # The relay says what this server is called there, and is not
         # taken at its word for a name that means this machine: that
         # would make every request here look relayed.
         true <- relay_name?(host),
         false <- :persistent_term.get({__MODULE__, :host}, nil) == host,
         do: :persistent_term.put({__MODULE__, :host}, host)

    ports =
      case status[:ports] do
        [first, last] -> first..last//1
        _ -> nil
      end

    if :persistent_term.get({__MODULE__, :ports}, nil) != ports,
      do: :persistent_term.put({__MODULE__, :ports}, ports)

    Loopyard.broadcast(@topic, :remote)
    {:noreply, %{state | status: Map.take(status, [:up, :origin, :error])}}
  end

  # The certificate came, or did not.
  def handle_info({:DOWN, ref, _, _, reason}, %{asking: ref} = state) when is_reference(ref) do
    # However the asking ended, nothing is being proved any more.
    :persistent_term.erase({__MODULE__, :proving})
    state = %{state | asking: nil}

    state =
      case reason do
        {:asked, {:ok, pem}} ->
          Loopyard.write_private!(signed_file(), pem)

          if state.config,
            do: %{state | failed: nil} |> detach() |> attach(state.config),
            else: state

        {:asked, {:error, text}} ->
          %{state | failed: text}

        other ->
          %{state | failed: "asking for the certificate stopped: #{inspect(other)}"}
      end

    Loopyard.broadcast(@topic, :remote)
    {:noreply, state}
  end

  # Once a day: a certificate with under a month left is asked for again,
  # and one that was wanted and never came is tried again.
  def handle_info(:renew, state) do
    Process.send_after(self(), :renew, :timer.hours(24))
    signed = signed()
    soon = System.os_time(:second) + 30 * 86_400

    # One that ran out is not shown: this server's own goes back up, which
    # the app takes as it always did.
    state =
      if browsers?() and signed == nil and state.config != nil,
        do: state |> detach() |> attach(state.config),
        else: state

    state =
      if browser_wanted?() and state.config != nil and state.asking == nil and
           (signed == nil or signed.until < soon),
         do: ask(state),
         else: state

    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # --- browser access: a certificate an authority signed, for the same key ---

  defp browser_wanted?, do: match?(%{"browser" => true}, Settings.get("remote"))

  defp signed_file, do: Path.join(ServerKey.dir(), "remote-signed.pem")

  # The signed certificate, if there is one worth showing: for this
  # server's key, and not run out. `%{file:, until:}` or nil.
  defp signed do
    with {:ok, pem} <- File.read(signed_file()),
         [{:Certificate, der, _} | _] <- :public_key.pem_decode(pem),
         true <- Loopyard.Pin.of_cert(der) == ServerKey.pin(),
         until when is_integer(until) <- not_after(der),
         true <- until > System.os_time(:second) do
      %{file: signed_file(), until: until}
    else
      _ -> nil
    end
  end

  defp not_after(der) do
    {:OTPCertificate, tbs, _, _} = :public_key.pkix_decode_cert(der, :otp)
    {:Validity, _, time} = elem(tbs, 5)
    :pubkey_cert.time_str_2_gregorian_sec(time) - 62_167_219_200
  rescue
    _ -> nil
  end

  # Ask the authority, apart from this process: it takes a while, and the
  # relay's link must go on being kept meanwhile.
  defp ask(%{asking: ref} = state) when is_reference(ref), do: state

  defp ask(state) do
    case names(state) do
      [] ->
        %{state | failed: "This server has no name at the relay yet."}

      names ->
        directory =
          if System.get_env("LOOPYARD_ACME") == "staging",
            do: Loopyard.Acme.staging(),
            else: Loopyard.Acme.production()

        {_pid, ref} =
          spawn_monitor(fn ->
            exit({:asked, Loopyard.Acme.issue(names, &prove/2, directory: directory)})
          end)

        %{state | asking: ref, failed: nil}
    end
  end

  # The name browsers will use: the one the relay gave, unless the owner
  # named another the relay answers to.
  defp names(state) do
    case Settings.get("remote") do
      %{"browser_name" => name} when is_binary(name) and name != "" ->
        [name]

      _ ->
        with %{origin: origin} when is_binary(origin) <- state.status,
             %URI{host: host} when is_binary(host) <- URI.parse(origin),
             do: [host],
             else: (_ -> [])
    end
  end

  # Show the authority its challenge: a listener on loopback that answers
  # `acme-tls/1` with a certificate carrying it, which the relay's client
  # hands the authority's connection to (`proof_target`). Returns what to
  # call when the authority has looked.
  defp prove(name, digest) do
    key = :public_key.der_encode(:ECPrivateKey, ServerKey.key())

    {:ok, listen} =
      :ssl.listen(0, [
        :binary,
        ip: {127, 0, 0, 1},
        active: false,
        reuseaddr: true,
        cert: ServerKey.proof_cert(name, digest),
        key: {:ECPrivateKey, key},
        versions: [:"tlsv1.2", :"tlsv1.3"],
        alpn_preferred_protocols: ["acme-tls/1"],
        log_level: :error
      ])

    {:ok, {_ip, port}} = :ssl.sockname(listen)
    acceptor = spawn(fn -> accept(listen) end)
    :persistent_term.put({__MODULE__, :proving}, {{127, 0, 0, 1}, port})

    fn ->
      :persistent_term.erase({__MODULE__, :proving})
      Process.exit(acceptor, :kill)
      :ssl.close(listen)
    end
  end

  defp accept(listen) do
    with {:ok, socket} <- :ssl.transport_accept(listen, 120_000) do
      spawn(fn ->
        with {:ok, socket} <- :ssl.handshake(socket, 10_000) do
          Process.sleep(500)
          :ssl.close(socket)
        end
      end)

      accept(listen)
    end
  end
end
