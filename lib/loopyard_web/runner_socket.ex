defmodule LoopyardWeb.RunnerSocket do
  @moduledoc """
  The mothership's end of a runner's connection.

  A runner dials `/runner/websocket` with its machine's join token in the
  `x-loopyard-token` header; without a known token the connection is refused
  before any frame is read. After that each binary frame is one
  `Loopyard.Wire` term, decoded safely and only if it is in the vocabulary a
  runner may speak. What arrives is handed on untouched: this module does not
  know what the processes are.
  """
  @behaviour Phoenix.Socket.Transport

  alias Loopyard.{Agents, Machines, Wire}

  @impl true
  def child_spec(_opts), do: :ignore

  @impl true
  def connect(%{connect_info: info}) do
    token = for({"x-loopyard-token", value} <- info[:x_headers] || [], do: value) |> List.first()

    case Machines.authenticate(token) do
      {:ok, machine} -> {:ok, %{machine: machine.id, attached: false}}
      :error -> :error
    end
  end

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_in({frame, opts}, state) do
    with :binary <- opts[:opcode], {:ok, term} <- Wire.decode_from_runner(frame) do
      receive_term(term, state)
    else
      _ -> {:ok, state}
    end
  end

  defp receive_term({:hello, _name, wire, procs, facts}, state) do
    if wire == Wire.version() do
      Machines.attach(state.machine, self(), facts, procs)
      {:ok, %{state | attached: true}}
    else
      # A runner from another version. The one this mothership started itself
      # is replaced at once; any other has to be updated where it runs, so it
      # is told why and the Machines page says so.
      Loopyard.LocalRunner.outdated(state.machine)
      Machines.turned_away(state.machine, wire)
      send(self(), :close)
      {:push, {:binary, Wire.encode({:unwelcome, Wire.version()})}, state}
    end
  end

  # Nothing is accepted from a runner that has not said hello.
  defp receive_term(_term, %{attached: false} = state), do: {:ok, state}

  defp receive_term(port, state) when elem(port, 0) in [:ports, :port_opened, :port_closed] do
    Loopyard.Ports.from_runner(state.machine, port)
    {:ok, state}
  end

  defp receive_term(tunnel, state) when elem(tunnel, 0) in [:tcp_data, :tcp_ack, :tcp_close] do
    Loopyard.Ports.tunnel(state.machine, tunnel)
    {:ok, state}
  end

  defp receive_term({:vitals, report}, state) do
    Machines.vitals(state.machine, report)
    {:ok, state}
  end

  defp receive_term(message, state) do
    Agents.from_runner(state.machine, message)
    {:ok, state}
  end

  @impl true
  def handle_info({:send, term}, state), do: {:push, {:binary, Wire.encode(term)}, state}
  def handle_info(:close, state), do: {:stop, :normal, state}
  def handle_info(_other, state), do: {:ok, state}

  @impl true
  def terminate(_reason, _state), do: :ok
end
