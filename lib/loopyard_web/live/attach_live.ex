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

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} = agent ->
        {:ok,
         socket
         |> assign(id: id, agent: agent, page_title: "Attach")
         |> allow_upload(:files,
           accept: :any,
           max_entries: 10,
           max_file_size: 80_000_000,
           auto_upload: true,
           progress: &progress/3
         )
         |> allow_upload(:camera,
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
      consume_uploaded_entry(socket, entry, fn %{path: path} ->
        {:ok,
         Attached.put(
           socket.assigns.id,
           socket.assigns[:me],
           path,
           entry.client_name,
           entry.client_type
         )}
      end)

      left = Enum.reject(socket.assigns.uploads[name].entries, &(&1.ref == entry.ref))
      other = if name == :files, do: :camera, else: :files

      if left == [] and socket.assigns.uploads[other].entries == [],
        do: {:noreply, push_event(socket, "dismiss", %{})},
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
    <div
      id="attach-sheet"
      data-shell-present="sheet"
      phx-hook="Dismiss"
      class="mx-auto max-w-md px-4 pb-6 pt-2"
    >
      <%!-- Done: goes back to the chat in a browser. The app draws its own
      sheet's title and ✕ in this row's place (`data-shell-chrome`). --%>
      <div
        data-shell-chrome="header"
        data-shell-title="Attach"
        class="flex items-center gap-3 px-3 pb-2 pt-1"
      >
        <h1 class="min-w-0 flex-1 text-title font-semibold">Attach</h1>
        <a
          href={~p"/agents/#{@id}"}
          data-shell="dismiss"
          data-dismiss
          class={[
            "focus-ring inline-flex min-h-11 items-center rounded-lg px-3 text-body font-semibold",
            tone_class(:live)
          ]}
        >
          Done
        </a>
      </div>
      <form id="attach-form" phx-change="validate">
        <label class={[
          "focus-ring flex min-h-14 w-full cursor-pointer items-center gap-3 rounded-xl px-3 text-lead",
          hover_class()
        ]}>
          <svg
            class="h-6 w-6 flex-none"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            stroke-width="1.8"
            stroke-linecap="round"
            stroke-linejoin="round"
            aria-hidden="true"
          >
            <path d="M3 7.5A1.5 1.5 0 0 1 4.5 6h4.4l1.8 2h8.8A1.5 1.5 0 0 1 21 9.5v8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5v-10Z" />
          </svg>
          Photos or files <.live_file_input upload={@uploads.files} class="sr-only" />
        </label>
        <label class={[
          "focus-ring flex min-h-14 w-full cursor-pointer items-center gap-3 rounded-xl px-3 text-lead",
          hover_class()
        ]}>
          <svg
            class="h-6 w-6 flex-none"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            stroke-width="1.8"
            stroke-linecap="round"
            stroke-linejoin="round"
            aria-hidden="true"
          >
            <path d="M3 8.5A1.5 1.5 0 0 1 4.5 7h2.3l1.4-2h7.6l1.4 2h2.3A1.5 1.5 0 0 1 21 8.5v9a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5v-9Z" />
            <circle cx="12" cy="13" r="3.5" />
          </svg>
          Camera <.live_file_input upload={@uploads.camera} capture="environment" class="sr-only" />
        </label>
      </form>
      <div
        :for={entry <- @uploads.files.entries ++ @uploads.camera.entries}
        class="flex items-center gap-3 px-3 pt-3 text-meta"
      >
        <span class="min-w-0 flex-1 truncate">{entry.client_name}</span>
        <span class={quiet_class()}>{entry.progress}%</span>
      </div>
      <p class={["px-3 pt-3 text-meta", quiet_class()]}>
        They go with your next message. You can also paste them into the message box.
      </p>
    </div>
    """
  end
end
