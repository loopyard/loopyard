defmodule Loopyard.LocalPeer do
  @moduledoc """
  Who is at the other end of a Unix socket in the server's home
  (`loopyard shell`, `loopyard server take`), as the kernel says: only the
  user Loopyard runs as is answered. Where it cannot be asked, the
  socket's own mode (0600) is the guard.
  """

  @doc "Whether the program connected at `socket` runs as the home's owner."
  def same_user?(socket) do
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
