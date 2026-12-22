defmodule LoopyardRunner.MachinePort do
  @moduledoc """
  A named port of the machine itself, forwarded to an owner at the server:
  the same machinery as an agent's port (`LoopyardRunner.Ports.dial/1` on
  this machine's loopback only, `LoopyardRunner.Forward` both ways,
  metered on the Wire), for a service the system runs rather than an agent.

  Which name is which port is the system's composed part: a profile says
  `"screen" => {:port, 5900}` (macOS's Screen Sharing), and another named
  port is one more line there (`LoopyardRunner.Systems`). The server sends
  only the name: a stream `{:service, name, id, %{}}` whose params name
  anything (a port, a host) is refused as not understood, so the server
  cannot point it at another port.

  Whether the service is on is whether something takes a connection there:
  asked at most once a minute for the machine's "services" fact
  (`state/1`), and again at each open, whose answer is kept as the latest.
  A port nothing listens on says `"off"`, and its stream is refused `:off`.
  `:loopyard_runner, :machine_ports` moves a name's port, for tests only.
  """

  alias LoopyardRunner.{Forward, Ports}

  @every_ms 60_000
  @max 8

  @doc "The port `name` is at here: the profile's, unless a test moved it."
  def port(name, port),
    do: Map.get(Application.get_env(:loopyard_runner, :machine_ports, %{}), name, port)

  @doc "`\"available\"` when something listens on it now, `\"off\"` when nothing does."
  def state(name, port) do
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(key(name), nil) do
      {at, said} when now - at < @every_ms ->
        said

      _ ->
        case dial(name, port) do
          {:ok, socket} ->
            :gen_tcp.close(socket)
            "available"

          _off ->
            "off"
        end
    end
  end

  @doc """
  A stream the server opened for `name`, in the process that is to carry
  it: what Tether is to answer. The port is dialled before it is accepted,
  so one that nothing listens on refuses (`:off`) rather than accepting
  and ending.
  """
  def accept(name, port, id, params)
      when params == %{} and is_binary(id) and byte_size(id) in 1..64 do
    cond do
      open(name) >= @max ->
        {:refuse, :busy}

      not match?({:ok, _}, Registry.register(LoopyardRunner.Registry, {name, id}, nil)) ->
        {:refuse, :busy}

      true ->
        case dial(name, port) do
          # Shown on the machine's Wire by its name ("Screen").
          {:ok, socket} ->
            {:accept, fn stream -> Forward.both(socket, stream, {String.to_atom(name)}) end}

          _off ->
            Registry.unregister(LoopyardRunner.Registry, {name, id})
            {:refuse, :off}
        end
    end
  end

  def accept(_name, _port, _id, _params), do: {:refuse, :not_understood}

  @doc "How many of `name` are carried here now."
  def open(name),
    do: Registry.select(LoopyardRunner.Registry, [{{{name, :_}, :_, :_}, [], [true]}]) |> length()

  defp dial(name, port) do
    answer = Ports.dial(port(name, port))
    said = if match?({:ok, _}, answer), do: "available", else: "off"
    now = System.monotonic_time(:millisecond)

    # Written only when it changed or went stale, so a busy machine does
    # not rewrite a persistent term at every open.
    case :persistent_term.get(key(name), nil) do
      {at, ^said} when now - at < div(@every_ms, 2) -> :ok
      _ -> :persistent_term.put(key(name), {now, said})
    end

    answer
  end

  defp key(name), do: {__MODULE__, name}

  @doc false
  # Forget what was last found, for tests.
  def forget(name), do: :persistent_term.erase(key(name))
end
