defmodule LoopyardWeb.Uploads do
  @moduledoc """
  A page's uploads that go on from where they were (`Loopyard.Arriving`,
  assets/js/uploads.js), for every page that takes files for an agent. A page
  from before them, or one without scripts of its own, sends LiveView's way.
  """
  use LoopyardWeb, :verified_routes

  alias Loopyard.Arriving
  alias Phoenix.LiveView

  @doc "`allow_upload/3`, going on from what is here where the page can."
  def allow(socket, name, opts) do
    resumes = LiveView.connected?(socket) && LiveView.get_connect_params(socket)["resumes"]
    opts = if resumes, do: [external: &begin/2] ++ opts, else: opts
    LiveView.allow_upload(socket, name, opts)
  end

  defp begin(entry, socket) do
    %{id: id} = socket.assigns
    Arriving.sweep(id, by(socket))

    taken =
      for {name, conf} <- socket.assigns.uploads,
          name != :__phoenix_refs_to_names__,
          {ref, %{key: key}} <- conf.entry_refs_to_metas,
          {name, ref} != {entry.upload_config, entry.ref},
          do: key

    key = Arriving.key(entry.client_name, entry.client_size, entry.client_last_modified, taken)
    {:ok, %{uploader: "Resume", key: key, url: ~p"/agents/#{id}/arriving/#{key}"}, socket}
  end

  @doc "Where a file that is up is, from what consuming it gives."
  def path(_socket, _entry, %{path: path}), do: {:ok, path}

  def path(socket, entry, %{key: key}) do
    path = Arriving.path(socket.assigns.id, by(socket), key)

    if Arriving.size(path) == entry.client_size,
      do: {:ok, path},
      else: {:error, "#{entry.client_name} did not arrive. Attach it again."}
  end

  @doc "The file has been taken."
  def forget(socket, %{key: key}), do: Arriving.forget(socket.assigns.id, by(socket), key)
  def forget(_socket, _meta), do: :ok

  defp by(socket) do
    case socket.assigns[:person] do
      %{id: id} -> id
      _ -> nil
    end
  end
end
