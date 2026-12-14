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
  holds a socket file in `/tmp` instead (`claim_file/2`).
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

  # Nothing is served on it: it is held. A socket file's callers are
  # answered and let go, so knocking on it never fills its queue (a full
  # queue refuses callers, which would look like nobody holding it).
  defp hold_forever({:file, socket, _path} = held) do
    spawn_link(fn -> answer(socket) end)
    receive do: (:release -> close(held))
  end

  defp hold_forever(held) do
    receive do: (:release -> close(held))
  end

  defp answer(socket) do
    case :gen_tcp.accept(socket) do
      {:ok, caller} ->
        :gen_tcp.close(caller)
        answer(socket)

      {:error, _closed} ->
        :ok
    end
  end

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

  # A socket file at one path for the whole machine (`/tmp`, not this
  # account's own temporary folder: a port is the machine's). Listened on
  # under a name of its own first, then linked into place: a link is made
  # only where nothing is, so of two starting at once exactly one gets it.
  # One there that nobody answers was left by a program that is gone, and
  # is cleared, once, before trying again.
  defp claim_file(port, tries \\ 2) do
    path = "/tmp/loopyard-port-#{port}.sock"
    mine = "#{path}.#{System.pid()}-#{System.unique_integer([:positive])}"

    with {:ok, socket} <- :gen_tcp.listen(0, [:binary, ifaddr: {:local, mine}, active: false]) do
      result =
        case File.ln(mine, path) do
          :ok ->
            {:ok, {:file, socket, path}}

          {:error, :eexist} ->
            :gen_tcp.close(socket)

            cond do
              answers?(path) -> {:error, :taken}
              tries > 0 and File.rm(path) == :ok -> :retry
              # Left by someone this account cannot clear: held, as far as
              # can be told.
              true -> {:error, :taken}
            end

          {:error, reason} ->
            :gen_tcp.close(socket)
            {:error, reason}
        end

      File.rm(mine)
      if result == :retry, do: claim_file(port, tries - 1), else: result
    end
  end

  defp answers?(path) do
    case :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 1_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      _ ->
        false
    end
  end

  defp close({:file, socket, path}) do
    File.rm(path)
    :gen_tcp.close(socket)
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
