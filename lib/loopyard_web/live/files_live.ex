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
    {:ok, socket |> assign(id: id) |> load()}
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
    <.shell
      panes={assigns[:panes] == true}
      active={:agents}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={@agent.name <> " · Files"}
      back={~p"/agents/#{@id}"}
      back_label={@agent.name}
      narrow
    >
      <.section label="Attached files" gutter>
        <.note :if={@dir} small quiet>
          What you attach to a message is also kept as a file on {(@machine && @machine.name) ||
            "the agent's machine"}, where the agent can open it later.
        </.note>
        <.note :if={!@dir and !@online} small quiet>
          Its machine is offline. What you attach is kept there as a file, for the agent to open
          later; a file can be removed once the machine is back.
        </.note>
        <.note :if={!@dir and @online} small quiet>
          This agent's machine runs an older Loopyard that does not keep attached files. Once it is
          updated, what you attach is kept there for the agent to open later.
        </.note>
      </.section>
      <.section>
        <.note :if={@files == []}>Nothing is kept yet.</.note>
        <.rows :if={@files != []} id="files">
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
      <.section :if={@dir} label="Where they are">
        <.facts
          id="files-facts"
          facts={[
            {"Folder", @dir, :literal},
            {"Kept", @files != [] && "#{length(@files)}, #{size(Uploads.bytes(@id))}"}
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
    </.shell>
    """
  end
end
