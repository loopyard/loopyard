defmodule LoopyardRunner.MCP.Connection do
  @moduledoc """
  One lifetime registration per MCP helper, plus a separate socket per call.
  A disappearing listener can be retried before sending. After sending, only
  the runner can replay a proposal, with the same reference, on its link.
  """

  @options [:binary, active: false, packet: 4]
  @unavailable "Loopyard's runner on this machine is not answering."

  def monitor(socket, agent) do
    owner = self()
    spawn(fn -> register(socket, agent, Process.monitor(owner), 250) end)
  end

  defp register(socket, agent, owner, backoff) do
    case watch(socket, agent) do
      nil ->
        retry(socket, agent, owner, backoff)

      conn ->
        case :inet.setopts(conn, active: :once) do
          :ok ->
            receive do
              :stop ->
                :gen_tcp.close(conn)

              {:DOWN, ^owner, :process, _, _} ->
                :gen_tcp.close(conn)

              {:tcp_closed, ^conn} ->
                retry(socket, agent, owner, 250)

              {:tcp_error, ^conn, _} ->
                :gen_tcp.close(conn)
                retry(socket, agent, owner, backoff)

              # The runner explicitly refused ownership. Never bypass that decision.
              {:tcp, ^conn, _} ->
                :gen_tcp.close(conn)
            end

          _ ->
            :gen_tcp.close(conn)
            retry(socket, agent, owner, backoff)
        end
    end
  end

  defp retry(socket, agent, owner, backoff) do
    receive do
      :stop -> :ok
      {:DOWN, ^owner, :process, _, _} -> :ok
    after
      backoff -> register(socket, agent, owner, min(30_000, backoff * 2))
    end
  end

  def watch(socket, agent) do
    case :gen_tcp.connect({:local, socket}, 0, @options, 1_000) do
      {:ok, conn} ->
        case :gen_tcp.send(conn, :erlang.term_to_binary({:watch_tools, agent})) do
          :ok ->
            conn

          _ ->
            :gen_tcp.close(conn)
            nil
        end

      _ ->
        nil
    end
  end

  def request(socket, term) do
    case connect(socket, [100, 300, 800]) do
      {:ok, conn} ->
        try do
          with :ok <- :gen_tcp.send(conn, :erlang.term_to_binary(term)),
               {:ok, bin} <- :gen_tcp.recv(conn, 0, timeout(term)),
               {kind, text} when kind in [:ok, :error] and is_binary(text) <-
                 :erlang.binary_to_term(bin, [:safe]) do
            {kind, text}
          else
            _ ->
              {:error,
               @unavailable <> " Delivery is uncertain. Check the result before trying again."}
          end
        rescue
          ArgumentError -> {:error, "The runner gave an answer this does not understand."}
        after
          :gen_tcp.close(conn)
        end

      _ ->
        {:error, @unavailable}
    end
  end

  defp connect(socket, delays) do
    case :gen_tcp.connect({:local, socket}, 0, @options, 1_000) do
      {:error, reason} when reason in [:enoent, :econnrefused, :timeout] and delays != [] ->
        Process.sleep(hd(delays))
        connect(socket, tl(delays))

      result ->
        result
    end
  end

  # The agent server owns the deadline for requests waiting on a person.
  defp timeout({:propose, _, %{"kind" => kind}}) when kind in ["do", "confirm", "message"],
    do: :infinity

  defp timeout(_), do: 30_000
end
