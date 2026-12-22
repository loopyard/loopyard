defmodule LoopyardWeb.FilesLive do
  @moduledoc """
  What a person attached to an agent's messages, as the files they became on
  the agent's machine (`Loopyard.Uploads`): where they are, how much room
  they take, and a way to remove one or all of them.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, Uploads}

  @every 3_000

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :look, @every)
    {:ok, socket |> assign(id: id, app: LoopyardWeb.Shell.app?(socket)) |> load()}
  end

  # The machine comes and goes, and a message sent elsewhere adds a file.
  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every)
    {:noreply, load(socket)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    agent = Agents.get(socket.assigns.id)
    files = if agent, do: Uploads.list(agent.id), else: []

    assign(socket,
      agent: agent,
      files: files,
      dir: agent && Uploads.dir(agent),
      machine: agent && Machines.get(agent.machine_id),
      online: agent != nil and Machines.attached?(agent.machine_id),
      page_title: if(agent, do: agent.name <> " · Files", else: "Files")
    )
  end

  @impl true
  def handle_event("remove", %{"name" => name}, socket), do: {:noreply, remove(socket, [name])}

  def handle_event("remove_all", _params, socket),
    do: {:noreply, remove(socket, Enum.map(socket.assigns.files, & &1["name"]))}

  defp remove(socket, names) do
    failed = Enum.find_value(names, &with(:ok <- Agents.unfile(socket.assigns.id, &1), do: nil))
    socket = load(socket)

    case failed do
      {:error, text} -> put_flash(socket, :error, text)
      _ -> socket
    end
  end

  defp picture?(file), do: String.starts_with?(file["type"] || "", "image/")

  @impl true
  def render(%{agent: nil} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:agents}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Files"
      back={~p"/"}
      back_label="Agents"
    >
      <.note>There is no such agent.</.note>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <%!-- A window of its own (a sheet on a phone), as every page the
    agent's column opens. --%>
    <.window
      app={@app}
      back={~p"/agents/#{@id}"}
      back_label={"Back to " <> @agent.name}
      title="Files"
      named={@agent.name <> " · Files"}
      facts={@agent.name}
      flash={@flash}
    >
      <.section :if={@files == [] or !@dir} gutter>
        <.note :if={@dir} quiet>
          No attachments yet.
        </.note>
        <.note :if={!@dir and !@online} small quiet>
          This machine is offline. You can remove files when it reconnects.
        </.note>
        <.note :if={!@dir and @online} small quiet>
          Update Loopyard on this machine to keep attachments.
        </.note>
      </.section>
      <.section :if={@files != []} label="Attached files">
        <.rows id="files">
          <.row :for={file <- @files}>
            <:icon>
              <img
                :if={picture?(file)}
                src={~p"/agents/#{@id}/artifacts/#{file["sha"]}?w=160"}
                alt=""
                loading="lazy"
                decoding="async"
                class="size-9 rounded object-cover"
              />
              <span :if={!picture?(file)} class={["grid size-9 place-items-center", quiet_class()]}>
                <.file_icon class="h-5 w-5" />
              </span>
            </:icon>
            <span class="literal block truncate">{file["name"]}</span>
            <span class={["block truncate text-meta", quiet_class()]}>
              {size(file["bytes"])} · {ago(file["at"])}
            </span>
            <:trail>
              <.button phx-click="remove" phx-value-name={file["name"]}>Remove</.button>
            </:trail>
          </.row>
        </.rows>
      </.section>
      <.section :if={@dir && @files != []} label="Attachment storage">
        <.facts
          id="files-facts"
          facts={[
            {"Machine", @machine && @machine.name},
            {"Folder", @dir, :literal},
            {"Total", "#{length(@files)} · #{size(Uploads.bytes(@id))}"}
          ]}
        />
      </.section>
      <.section :if={length(@files) > 1} gutter>
        <.actions>
          <.button kind={:danger} phx-click="remove_all">Remove all</.button>
        </.actions>
        <.note small quiet>
          A picture stays in the conversation after its file is removed.
        </.note>
      </.section>
    </.window>
    """
  end
end
