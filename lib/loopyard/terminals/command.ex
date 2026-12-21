defmodule Loopyard.Terminals.Command do
  @moduledoc """
  `loopyard shell MACHINE`: this terminal, put in raw mode, carried to a
  shell on that machine through the Loopyard running on this Mac
  (`Loopyard.Terminals.Local`, its `shell.sock`).

  The terminal itself is `loopyard-pty tty` (`LoopyardRunner.Pty`): it
  opens `/dev/tty`, puts it in raw mode, says its size and every change of
  it (SIGWINCH), and puts it back as it was when it ends, whatever ends
  it. Erlang has neither raw mode for a release's stdin nor SIGWINCH, so
  the helper does that and this only carries frames. The exit status is
  the shell's.
  """

  alias Loopyard.Terminals.Local
  alias LoopyardRunner.Pty

  @doc "Run it: the exit status to end with, and what to say first if anything."
  def run(machine) do
    with {:ok, socket} <- dial(),
         {:ok, tty} <- terminal(),
         {:ok, {rows, cols}} <- first_size(tty) do
      :ok =
        :gen_tcp.send(socket, [
          "o",
          machine,
          0,
          Integer.to_string(rows),
          0,
          Integer.to_string(cols)
        ])

      case :gen_tcp.recv(socket, 0, 30_000) do
        {:ok, "k"} ->
          :inet.setopts(socket, active: :once)
          pump(socket, tty)

        {:ok, "n" <> text} ->
          done(tty, 1, text)

        _ ->
          done(tty, 1, "Loopyard did not answer.")
      end
    end
  end

  defp dial do
    case :gen_tcp.connect({:local, Local.socket()}, 0, [:binary, packet: 4, active: false], 2_000) do
      {:ok, socket} ->
        {:ok, socket}

      {:error, _} ->
        {1,
         "Loopyard is not running out of #{Loopyard.home()}, or is a build without loopyard shell."}
    end
  end

  defp terminal do
    case Pty.open(["tty"], dir: Path.join(Loopyard.home(), "runner")) do
      {:ok, port} -> {:ok, port}
      :error -> {1, "This Loopyard was built without its terminal helper."}
    end
  end

  defp first_size(tty) do
    receive do
      {^tty, {:data, <<"r", rows::16, cols::16>>}} -> {:ok, {rows, cols}}
      {^tty, {:exit_status, _}} -> {1, ""}
    after
      5_000 -> {:ok, {24, 80}}
    end
  end

  defp pump(socket, tty) do
    receive do
      {^tty, {:data, "d" <> bytes}} ->
        :gen_tcp.send(socket, ["d", bytes])
        pump(socket, tty)

      {^tty, {:data, "r" <> size}} ->
        :gen_tcp.send(socket, ["r", size])
        pump(socket, tty)

      {^tty, {:exit_status, _}} ->
        :gen_tcp.close(socket)
        {1, ""}

      {:tcp, ^socket, "d" <> bytes} ->
        Pty.data(tty, bytes)
        :inet.setopts(socket, active: :once)
        pump(socket, tty)

      {:tcp, ^socket, <<"x", status::32-signed>>} ->
        done(tty, if(status < 0, do: 0, else: status), "")

      {:tcp, ^socket, "e" <> text} ->
        done(tty, 1, "\r\n" <> text)

      {:tcp, ^socket, _other} ->
        :inet.setopts(socket, active: :once)
        pump(socket, tty)

      {:tcp_closed, ^socket} ->
        done(tty, 1, "\r\nLoopyard stopped.")
    end
  end

  # The terminal put back first, so what is said lands on a terminal as
  # it was.
  defp done(tty, status, text) do
    try do
      Port.command(tty, "q")
    rescue
      ArgumentError -> :ok
    end

    receive do
      {^tty, {:exit_status, _}} -> :ok
    after
      2_000 -> :ok
    end

    {status, String.trim_leading(text, "\r\n")}
  end
end
