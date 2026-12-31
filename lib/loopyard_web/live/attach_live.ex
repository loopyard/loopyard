defmodule LoopyardWeb.AttachLive do
  @moduledoc """
  What + offers in the native app: photos or files, or the camera, in a
  sheet the app draws itself (`data-shell="sheet"`, and `shell:sheet` `fit`:
  as tall as these rows), so it moves as every iOS sheet does. What is chosen
  uploads here and waits for the person's next message (`Loopyard.Attached`),
  which the message box under the sheet shows at once; then the sheet closes
  itself. In a browser it is a page of its own that leads back to the chat.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Attached}
  alias LoopyardWeb.Uploads

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} = agent ->
        {:ok,
         socket
         |> assign(id: id, agent: agent, page_title: "Attach")
         |> Uploads.allow(:files,
           accept: :any,
           max_entries: 10,
           max_file_size: 80_000_000,
           auto_upload: true,
           progress: &progress/3
         )
         |> Uploads.allow(:camera,
           accept: ~w(image/* video/*),
           max_entries: 1,
           max_file_size: 80_000_000,
           auto_upload: true,
           progress: &progress/3
         )}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  # Each file, once it is all here, waits for the next message; when the last
  # is, the sheet goes.
  defp progress(name, entry, socket) do
    if entry.done? do
      consume_uploaded_entry(socket, entry, fn meta ->
        with {:ok, path} <- Uploads.path(socket, entry, meta) do
          Attached.put(
            socket.assigns.id,
            attaching(socket),
            path,
            entry.client_name,
            entry.client_type
          )

          Uploads.forget(socket, meta)
        end

        {:ok, nil}
      end)

      left = Enum.reject(socket.assigns.uploads[name].entries, &(&1.ref == entry.ref))
      other = if name == :files, do: :camera, else: :files

      if left == [] and socket.assigns.uploads[other].entries == [],
        do: {:noreply, Hyperkit.Shell.close(socket, ~p"/agents/#{socket.assigns.id}")},
        else: {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Not `shell:sheet` `fit` yet: Hyperkit 0.15.0 drew the page outside
    a fit sheet on a phone (the page at the top of the screen, the sheet
    empty below). A full sheet until that is fixed. --%>
    <.sheet id="attach-sheet" title="Attach" close={~p"/agents/#{@id}"}>
      <form id="attach-form" phx-change="validate">
        <.upload_option icon={:folder} label="Photos or files" upload={@uploads.files} />
        <.upload_option icon={:camera} label="Camera" upload={@uploads.camera} capture="environment" />
      </form>
      <div
        :for={upload <- [@uploads.files, @uploads.camera]}
        :if={upload.entries != []}
        class="space-y-near px-mid pt-mid text-meta"
      >
        <div :for={entry <- upload.entries}>
          <p class="truncate">{entry.client_name}</p>
          <.upload_progress upload={upload} entry={entry} />
        </div>
      </div>
      <p class={["px-mid pt-mid text-meta", quiet_class()]}>
        They go with your next message. You can also paste them into the message box.
      </p>
    </.sheet>
    """
  end

  attr :icon, :atom, required: true
  attr :label, :string, required: true
  attr :upload, :any, required: true
  attr :capture, :string, default: nil

  defp upload_option(assigns) do
    ~H"""
    <label class={[
      "focus-ring flex min-h-14 w-full cursor-pointer items-center gap-mid rounded-xl px-mid text-lead",
      hover_class()
    ]}>
      <.line_icon name={@icon} weight="1.8" /> {@label}
      <.live_file_input upload={@upload} capture={@capture} class="sr-only" />
    </label>
    """
  end

  # Whose waiting files these are: the person, by the id they were given.
  # A name is only a name, and another person may take it later.
  defp attaching(socket) do
    case socket.assigns[:person] do
      %{id: id} -> id
      _ -> nil
    end
  end
end
