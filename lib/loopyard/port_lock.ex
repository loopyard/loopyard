defmodule Loopyard.PortLock do
  @moduledoc """
  One Loopyard to a port, on the whole machine, whatever its home.

  The system lets a listener share a port with one already there: one that
  says `reuseport` (as Loopyard's own two listeners do, to have plain HTTP
  on loopback and TLS everywhere else on one port), or one bound to a
  single address beside one bound to all of them, which then takes the
  connections. Neither can be refused by the listeners themselves. So a
  Loopyard first holds the port at the loopback of the other family from
  the one it serves on (`[::1]` for a server on IPv4, `127.0.0.1` for one
  on IPv6), with nothing shared: the system gives that to one socket only,
  and takes it back the moment the program holding it ends, so a lock is
  never left behind by a crash. Every Loopyard asks for it before it
  listens, and the second is refused. A server on the other family
  already listens at that address itself, so it is refused all the same.

  A server on every IPv6 address, and any machine with no IPv6 loopback,
  holds a socket file in the temporary folder instead.
  """

  @ipv6_loopback {0, 0, 0, 0, 0, 0, 0, 1}

  @doc """
  Hold `port` for this program until it ends: `:ok`, or `{:error, why}`
  when another Loopyard holds it.
  """
  def hold(port, ip \\ {0, 0, 0, 0}) do
    case Process.whereis(name(port)) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        parent = self()

        {holder, ref} =
          spawn_monitor(fn ->
            case claim(port, ip) do
              {:ok, socket} ->
                Process.register(self(), name(port))
                send(parent, {self(), :held})
                hold_forever(socket)

              error ->
                send(parent, {self(), error})
            end
          end)

        receive do
          {^holder, :held} ->
            Process.demonitor(ref, [:flush])
            :ok

          {^holder, {:error, :taken}} ->
            {:error,
             "Port #{port} is held by another Loopyard on this machine. Stop it, or choose another: --port"}

          {^holder, {:error, reason}} ->
            {:error, "Could not hold port #{port}: #{inspect(reason)}"}

          {:DOWN, ^ref, :process, _, reason} ->
            {:error, "Could not hold port #{port}: #{inspect(reason)}"}
        after
          5_000 -> {:error, "Could not hold port #{port}: no answer"}
        end
    end
  end

  @doc "Whether some Loopyard on this machine holds `port`."
  def held?(port, ip \\ {0, 0, 0, 0}) do
    case claim(port, ip) do
      {:ok, socket} ->
        close(socket)
        false

      {:error, :taken} ->
        true

      _ ->
        false
    end
  end

  defp name(port), do: :"loopyard_port_lock_#{port}"

  # Nothing ever accepts on it: it is held, not served.
  defp hold_forever(socket) do
    receive do
      :release ->
        close(socket)
    end
  end

  # A server on every IPv6 address is on every IPv4 one too on Linux (dual
  # stack), where it would clash with a lock at 127.0.0.1: a socket file
  # holds its port instead. A server on IPv4 still cannot start beside it,
  # since its own loopback listener is refused by this one's.
  defp claim(port, {0, 0, 0, 0, 0, 0, 0, 0}), do: claim_file(port)

  defp claim(port, ip) when tuple_size(ip) == 8 do
    case :gen_tcp.listen(port, [:inet, ip: {127, 0, 0, 1}, reuseaddr: false, backlog: 1]) do
      {:ok, socket} -> {:ok, {:tcp, socket}}
      {:error, :eaddrinuse} -> {:error, :taken}
      {:error, reason} -> {:error, reason}
    end
  end

  defp claim(port, _ip) do
    case :gen_tcp.listen(port, [:inet6, ip: @ipv6_loopback, reuseaddr: false, backlog: 1]) do
      {:ok, socket} -> {:ok, {:tcp, socket}}
      {:error, :eaddrinuse} -> {:error, :taken}
      {:error, _no_ipv6} -> claim_file(port)
    end
  end

  # No IPv6 loopback: a socket file, taken by being the one listening on it.
  defp claim_file(port) do
    path = Path.join(System.tmp_dir!(), "loopyard-port-#{port}.sock")

    case LoopyardRunner.Single.claim(path) do
      {:ok, socket} -> {:ok, {:file, socket}}
      :taken -> {:error, :taken}
      {:error, reason} -> {:error, reason}
    end
  end

  defp close({_, socket}), do: :gen_tcp.close(socket)

  @doc false
  # For tests: let the port go.
  def release(port) do
    case Process.whereis(name(port)) do
      nil ->
        :ok

      pid ->
        ref = Process.monitor(pid)
        send(pid, :release)

        receive do
          {:DOWN, ^ref, :process, _, _} -> :ok
        after
          2_000 -> :ok
        end
    end
  end
end
