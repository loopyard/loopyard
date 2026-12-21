defmodule Loopyard.Terminals.Local do
  @moduledoc """
  `loopyard shell <machine>`'s way in, on this server's own Mac: a socket
  file in the server's home (`shell.sock`), as `loopyard server stop` and
  `loopyard open` reach the running server through its files. Being able
  to open it is the proof, as for those: the person at this Mac's command
  line, as the user the server runs as. The socket is the owner's alone
  (0600, in the server's home), and a connection is taken only from a
  process of that same user (the peer's credentials, asked of the system).

  It opens a terminal with `Loopyard.Terminals.open/3`, the same function
  and gate as the Terminal page, as `:command_line`. A machine's key
  never reaches here: runners have no way to open a shell, on their own
  machine or another, since only the server opens streams.

  Frames, four bytes of length then a kind:

    * the command sends `o` and `machine\\0rows\\0cols` first, then `d`
      bytes typed and `r` rows:16 cols:16;
    * the server answers `k` (opened) or `n` and what to say, then `d`
      bytes shown, and at the end `x` status:32 (-1 for none) or `e` and
      what to say.
  """
  use GenServer
  require Logger

  alias Loopyard.{Machines, Terminals}

  def socket, do: Loopyard.path("shell.sock")

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    path = Keyword.fetch!(opts, :path)
    File.rm(path)

    case :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false, packet: 4]) do
      {:ok, listener} ->
        File.chmod(path, 0o600)
        me = self()
        spawn_link(fn -> accept(listener, me) end)
        {:ok, %{listener: listener, path: path}}

      {:error, reason} ->
        Logger.warning("loopyard shell cannot be reached: #{inspect(reason)}")
        :ignore
    end
  end

  @impl true
  def terminate(_reason, state), do: File.rm(state.path)

  defp accept(listener, owner) do
    case :gen_tcp.accept(listener) do
      {:ok, caller} ->
        pid = spawn(fn -> receive(do: (:go -> serve(caller))) end)
        :gen_tcp.controlling_process(caller, pid)
        send(pid, :go)
        accept(listener, owner)

      {:error, _closed} ->
        :ok
    end
  end

  defp serve(socket) do
    with true <-
           same_user?(socket) || {:error, "Only the user Loopyard runs as can open a shell here."},
         {:ok, "o" <> ask} <- :gen_tcp.recv(socket, 0, 5_000),
         [text, rows, cols] <- String.split(ask, <<0>>),
         {rows, ""} <- Integer.parse(rows),
         {cols, ""} <- Integer.parse(cols),
         {:ok, machine} <- find(text) do
      case Terminals.open(machine.id, :command_line, %{rows: rows, cols: cols}) do
        {:ok, id} ->
          :ok = :gen_tcp.send(socket, "k")
          :inet.setopts(socket, active: :once)
          pump(socket, id, machine.name)

        {:error, reason} ->
          say(socket, Terminals.words(reason, machine.name))
      end
    else
      {:error, text} when is_binary(text) -> say(socket, text)
      _ -> say(socket, "That is not how loopyard shell asks.")
    end
  end

  defp say(socket, text) do
    :gen_tcp.send(socket, "n" <> text)
    :gen_tcp.close(socket)
  end

  defp pump(socket, id, name) do
    receive do
      {:tcp, ^socket, "d" <> bytes} ->
        Terminals.input(id, bytes)
        :inet.setopts(socket, active: :once)
        pump(socket, id, name)

      {:tcp, ^socket, <<"r", rows::16, cols::16>>} ->
        Terminals.resize(id, rows, cols)
        :inet.setopts(socket, active: :once)
        pump(socket, id, name)

      {:tcp, ^socket, _other} ->
        :inet.setopts(socket, active: :once)
        pump(socket, id, name)

      {:tcp_closed, ^socket} ->
        Terminals.close(id)

      {:tcp_error, ^socket, _} ->
        Terminals.close(id)

      {:terminal, ^id, {:out, bytes}} ->
        case :gen_tcp.send(socket, ["d", bytes]) do
          :ok ->
            Terminals.taken(id, byte_size(bytes))
            pump(socket, id, name)

          {:error, _} ->
            Terminals.close(id)
        end

      {:terminal, ^id, {:exited, status}} ->
        :gen_tcp.send(socket, <<"x", status || -1::32-signed>>)
        :gen_tcp.close(socket)

      {:terminal, ^id, {:ended, reason}} ->
        :gen_tcp.send(socket, "e" <> Terminals.words(reason, name))
        :gen_tcp.close(socket)
    end
  end

  @doc """
  The machine `text` names: its id, else its name (any case).
  `{:ok, machine}`, or `{:error, text}` listing the machines there are.
  """
  def find(text) do
    machines = Machines.list() |> Enum.map(& &1.machine)
    wanted = String.downcase(String.trim(text))

    case Enum.find(machines, &(&1.id == text)) do
      nil ->
        case Enum.filter(machines, &(String.downcase(&1.name) == wanted)) do
          [one] ->
            {:ok, one}

          [] ->
            {:error, "There is no machine called #{inspect(text)}. " <> listed(machines)}

          some ->
            {:error,
             "More than one machine is called #{inspect(text)}; say which by its id. " <>
               listed(some)}
        end

      machine ->
        {:ok, machine}
    end
  end

  defp listed([]), do: "There are no machines."

  defp listed(machines) do
    "The machines:\n" <>
      Enum.map_join(machines, "\n", fn m -> "  #{m.name}  (id #{m.id})" end)
  end

  # The process at the other end runs as the user that owns the server's
  # home: asked of the system (LOCAL_PEERCRED on macOS, SO_PEERCRED on
  # Linux). Where it cannot be asked, the socket's own mode is the guard.
  defp same_user?(socket) do
    with {:ok, %File.Stat{uid: owner}} <- File.stat(Loopyard.home()),
         {:ok, uid} <- peer_uid(socket, :os.type()) do
      uid == owner
    else
      :unknown -> true
      _ -> false
    end
  end

  defp peer_uid(socket, {:unix, :darwin}) do
    case :inet.getopts(socket, [{:raw, 0, 1, 76}]) do
      {:ok, [{:raw, 0, 1, <<_version::native-32, uid::native-32, _::binary>>}]} -> {:ok, uid}
      _ -> :error
    end
  end

  defp peer_uid(socket, {:unix, :linux}) do
    case :inet.getopts(socket, [{:raw, 1, 17, 12}]) do
      {:ok, [{:raw, 1, 17, <<_pid::native-32, uid::native-32, _gid::native-32>>}]} -> {:ok, uid}
      _ -> :error
    end
  end

  defp peer_uid(_socket, _os), do: :unknown
end
