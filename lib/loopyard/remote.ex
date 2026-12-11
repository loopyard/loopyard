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

  That is the only way. A browser cannot take it: it will not open a name
  whose certificate no authority signed, and this server's is its own. So
  browsers reach this server on its own network or over a VPN, not through
  the relay.

  Everything that arrives this way arrives from loopback. Nothing here or
  anywhere else may take "it came from this machine" to mean "it is the
  owner": the front door is the same for it as for the network.
  """
  use GenServer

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
  What a place on Loopyard's relay is sold as in the App Store: the product
  ids the app is asked about. The relay knows the same ones.
  """
  def plans, do: ~w(ai.loopyard.app.remote.monthly ai.loopyard.app.remote.yearly)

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

  @doc "Whether `host` is this server's name at the relay."
  def relayed?(host) when is_binary(host) do
    # Kept where any request can read it without waiting on this process,
    # and kept while the relay is being used at all: a moment's drop of the
    # link to the relay does not make its address an ordinary one.
    case :persistent_term.get({__MODULE__, :host}, nil) do
      nil -> false
      name -> name == host |> String.downcase() |> String.trim_trailing(".")
    end
  end

  def relayed?(_host), do: false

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
  Hand on proof of a subscription to Loopyard's relay: what the App Store
  signed, as the app gave it to the page. Loopyard's shop (loopyard.ai)
  checks it and tells the relay this server has a place; nothing here
  judges it. `:ok`, or `{:error, text}` with the shop's own sentence, or
  that it could not be reached.

  The receipt is kept, so the page knows there is a subscription to manage
  and it can be shown again, and it goes to Loopyard's own shop only.
  """
  def subscribed(receipt) when is_binary(receipt) and byte_size(receipt) in 100..20_000 do
    with %{shop: shop} when is_binary(shop) <- gateway(),
         :ok <- claim(shop, receipt) do
      Settings.put("remote_receipt", receipt)
      if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :again, 15_000)
      :ok
    else
      {:error, text} -> {:error, text}
      _ -> {:error, "This relay is not one a subscription is for."}
    end
  end

  def subscribed(_receipt), do: {:error, "That is not a receipt."}

  @doc "Whether a receipt is kept (not whether the relay still honours it)."
  def subscribed?, do: is_binary(Settings.get("remote_receipt"))

  defp claim(shop, receipt) do
    body = Jason.encode!(%{receipt: receipt, pin: ServerKey.pin()})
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
      {:ok, {{_, 200, _}, _, _}} ->
        :ok

      {:ok, {{_, 422, _}, _, body}} ->
        case Jason.decode(body) do
          {:ok, %{"error" => text}} when is_binary(text) -> {:error, text}
          _ -> {:error, "The App Store's receipt was not accepted."}
        end

      _ ->
        {:error,
         "Loopyard could not be reached to check the purchase. It is tried again when this page is opened."}
    end
  end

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

    {:ok, attach(%{config: nil, listener: nil, client: nil, status: nil}, config)}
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
    %{state | config: nil, listener: nil, client: nil, status: nil}
  end

  @impl true
  def handle_call(:status, _from, state), do: {:reply, state.status, state}
  def handle_call(:config, _from, state), do: {:reply, state.config, state}

  def handle_call({:on, config}, _from, state) do
    {host, port} = config[:relay]

    Settings.put("remote", %{
      "relay" => "#{host}:#{port}",
      "name" => config[:name],
      "key" => config[:relay_key]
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
         false <- :persistent_term.get({__MODULE__, :host}, nil) == host,
         do: :persistent_term.put({__MODULE__, :host}, host)

    Loopyard.broadcast(@topic, :remote)
    {:noreply, %{state | status: Map.take(status, [:up, :origin, :error])}}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
