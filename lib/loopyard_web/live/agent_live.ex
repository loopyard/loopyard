defmodule LoopyardWeb.AgentLive do
  @moduledoc """
  One agent's conversation: what Claude said and did (with screenshots where
  they happened), the box to write in, and what can be done to the agent —
  interrupt, stop, change model, continue on another account.

  The page is a fixed shell: the bar and the message box stay put and only the
  conversation scrolls.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.{Accounts, Agents, Artifacts, Ports}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Accounts.subscribe()
          Ports.subscribe()
        end

        view = Agents.view(id)

        socket =
          socket
          |> assign(
            id: id,
            panel: false,
            editing: nil,
            accounts: Accounts.list(),
            watch_url: nil,
            origin: ""
          )
          |> assign(open: Loopyard.Settings.get("open_tools", false))
          |> assign(links: %{}, looking: nil, ports: Ports.for_agent(id))
          |> summary(view)
          |> stream_configure(:items, dom_id: &dom_id/1)
          |> tail(view.items)
          |> allow_upload(:images,
            accept: ~w(.png .jpg .jpeg .gif .webp),
            max_entries: 10,
            max_file_size: 8_000_000,
            auto_upload: true
          )

        {:ok, socket}

      _ ->
        {:ok,
         socket |> put_flash(:error, "That agent does not exist.") |> push_navigate(to: ~p"/")}
    end
  end

  # The address this page was opened at, so a link made here works from
  # wherever the person is (this Mac's name, a Tailscale address).
  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, authority: authority} = URI.parse(uri)

    # Come from one message's or command's own page (`ItemLive`, "View in
    # chat"): the conversation opens on it and marks it for a moment. Only what an item's id in the page can be made of is let
    # through, since it is written into a style rule.
    at =
      case params["at"] do
        item when is_binary(item) -> if item =~ ~r/\A[A-Za-z0-9_-]+\z/, do: "i-" <> item
        _ -> nil
      end

    socket = assign(socket, origin: "#{scheme}://#{authority}", at: at)

    # An address further back than what is on the page: the page is drawn
    # again from just before it.
    socket =
      with true <- is_binary(at),
           items = Agents.view(socket.assigns.id).items,
           index when is_integer(index) <- Enum.find_index(items, &(dom_id(&1) == at)),
           true <- index < socket.assigns.earlier do
        tail(socket, items, max(index - 3, 0))
      else
        _ -> socket
      end

    {:noreply, if(at, do: push_event(socket, "at", %{id: at}), else: socket)}
  end

  # A conversation opens on its end: only the latest items are drawn, which
  # is what is looked at and is quick however long the conversation is. What
  # came before is drawn a piece at a time when it is scrolled up to
  # (`earlier`). `held` is what is not on the page, so a late change to one
  # of those is not mistaken for something new.
  @tail 60

  defp tail(socket, items, from \\ nil) do
    from = from || max(length(items) - @tail, 0)
    {held, shown} = Enum.split(items, from)

    socket
    |> assign(
      earlier: from,
      held: MapSet.new(held, & &1.id),
      queued: Enum.filter(items, & &1[:waiting])
    )
    |> stream(:items, Enum.reject(shown, & &1[:waiting]), reset: true)
  end

  # A message that is waiting is not in the conversation yet: it is held over
  # the message box, and takes its place at the end when it is sent.
  defp arrive(item, socket) do
    queued = Enum.reject(socket.assigns.queued, &(&1.id == item.id))
    was? = length(queued) != length(socket.assigns.queued)

    cond do
      item[:waiting] ->
        assign(socket, queued: Enum.sort_by([item | queued], & &1.n))

      item[:gone] ->
        assign(socket, queued: queued)

      was? ->
        socket |> assign(queued: queued) |> stream_insert(:items, item, at: -1)

      true ->
        stream_insert(socket, :items, item)
    end
  end

  defp summary(socket, view) do
    assign(socket,
      agent: view.agent,
      status: view.status,
      meter: view.meter,
      models: view.models,
      model_now: view.model_now,
      going: view.going,
      spent: view.spent,
      # A window left open says what its agent is doing in its tab.
      page_title: "#{view.agent.name} · #{view.status |> status_words() |> elem(0)}"
    )
    |> look()
  end

  # A background command that serves something says where in what it prints
  # (a dev server's "listening on http://localhost:3000"). While one is going
  # with no address found yet, the end of its output is asked for every few
  # seconds; found, it is a link beside the command.
  defp look(socket) do
    missing? =
      Enum.any?(
        socket.assigns.going,
        &(not &1.agent and not is_map_key(socket.assigns.links, &1.tool))
      )

    if connected?(socket) and missing? and socket.assigns.looking == nil,
      do: assign(socket, looking: Process.send_after(self(), :look, 3_000)),
      else: socket
  end

  defp address(text) do
    case Regex.run(
           ~r"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d{2,5})(/[\x21-\x7E]*)?",
           text
         ) do
      [_, port] -> {port, "/"}
      [_, port, path] -> {port, path}
      _ -> nil
    end
  end

  # The same port on the machine this page was reached at: `localhost` in a
  # command's output means the agent's machine, not the reader's.
  defp link_to(origin, {port, path}) do
    host = URI.parse(origin).host || "localhost"
    "http://#{host}:#{port}#{path}"
  end

  # --- from the agent ---

  @impl true
  def handle_info({:agent_items, _id, items}, socket) do
    held = socket.assigns.held

    {:noreply,
     items
     |> Enum.reject(&MapSet.member?(held, &1.id))
     |> Enum.reduce(socket, &arrive/2)}
  end

  def handle_info({:agent_view, id}, socket) do
    case Agents.summary(id) do
      %{agent: _} = view -> {:noreply, summary(socket, view)}
      _ -> {:noreply, push_navigate(socket, to: ~p"/")}
    end
  end

  def handle_info({:ports, :changed}, socket),
    do: {:noreply, assign(socket, ports: Ports.for_agent(socket.assigns.id))}

  def handle_info({:accounts, _}, socket),
    do: {:noreply, assign(socket, accounts: Accounts.list())}

  def handle_info(:look, socket) do
    socket = assign(socket, looking: nil)

    for task <- socket.assigns.going,
        not task.agent,
        not is_map_key(socket.assigns.links, task.tool),
        do: Agents.peek(socket.assigns.id, task.tool)

    {:noreply, look(socket)}
  end

  def handle_info({:task_output, tool, tail}, socket) when is_binary(tail) do
    case address(tail) do
      nil -> {:noreply, socket}
      found -> {:noreply, update(socket, :links, &Map.put(&1, tool, found))}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # --- from the person ---

  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  # Whether every tool's input and output is shown without being asked for.
  # It is the owner's choice for every agent, so it is kept, and what is on
  # the page is drawn again with it.
  def handle_event("open_tools", %{"open" => open}, socket) do
    open = open == "true"
    Loopyard.Settings.put("open_tools", open)

    {:noreply,
     socket
     |> assign(open: open)
     |> tail(Agents.view(socket.assigns.id).items, socket.assigns.earlier)}
  end

  # The piece before what is on the page, put above it.
  def handle_event("earlier", _params, socket) do
    {before, _shown} = Enum.split(Agents.view(socket.assigns.id).items, socket.assigns.earlier)
    piece = Enum.take(before, -@tail)

    socket =
      piece
      |> Enum.reverse()
      |> Enum.reduce(socket, &stream_insert(&2, :items, &1, at: 0))

    {:noreply,
     assign(socket,
       earlier: socket.assigns.earlier - length(piece),
       held: Enum.reduce(piece, socket.assigns.held, &MapSet.delete(&2, &1.id))
     )}
  end

  def handle_event("drop_image", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :images, ref)}

  def handle_event("send", %{"text" => text}, socket) do
    images =
      consume_uploaded_entries(socket, :images, fn %{path: path}, entry ->
        {:ok, %{media_type: entry.client_type, data: path |> File.read!() |> Base.encode64()}}
      end)
      |> Enum.filter(&Artifacts.image?(&1.media_type))

    text = String.trim(text)

    if text == "" and images == [] do
      {:noreply, socket}
    else
      Agents.send_message(socket.assigns.id, text, images, socket.assigns.me)
      {:noreply, push_event(socket, "sent", %{})}
    end
  end

  def handle_event("unsend_all", _params, socket) do
    Enum.each(socket.assigns.queued, &Agents.unsend(socket.assigns.id, &1.n))
    {:noreply, socket}
  end

  def handle_event(event, %{"n" => n}, socket) when event in ["unsend", "send_now"] do
    case Integer.parse(n) do
      {n, ""} when event == "unsend" -> Agents.unsend(socket.assigns.id, n)
      {n, ""} -> Agents.send_now(socket.assigns.id, n)
      _ -> :ok
    end

    {:noreply, socket}
  end

  def handle_event("interrupt", _params, socket),
    do: act(socket, Agents.interrupt(socket.assigns.id))

  def handle_event("stop", _params, socket),
    do: act(assign(socket, panel: false), Agents.stop(socket.assigns.id))

  def handle_event("panel", _params, socket), do: {:noreply, update(socket, :panel, &(not &1))}

  # One row of the settings is open at a time; pressing the open one shuts it.
  def handle_event("edit", %{"row" => row}, socket),
    do: {:noreply, update(socket, :editing, &if(&1 == row, do: nil, else: row))}

  def handle_event("answer", %{"id" => request_id, "answer" => answer}, socket)
      when answer in ["allow", "deny"],
      do:
        act(socket, Agents.answer(socket.assigns.id, request_id, String.to_existing_atom(answer)))

  def handle_event(
        "answer_question",
        %{"request_id" => request_id, "text" => texts} = params,
        socket
      ) do
    answers =
      for {index, question} <- texts, into: %{} do
        typed = String.trim(get_in(params, ["other", index]) || "")
        chosen = params |> get_in(["choice", index]) |> List.wrap() |> Enum.join(", ")
        {question, if(typed != "", do: typed, else: chosen)}
      end

    if Enum.any?(answers, fn {_question, answer} -> answer == "" end),
      do: {:noreply, put_flash(socket, :error, "Answer each question first.")},
      else:
        act(
          clear_flash(socket),
          Agents.answer(socket.assigns.id, request_id, {:answers, answers})
        )
  end

  def handle_event("move", %{"to" => to, "mode" => mode}, socket) when mode in ["drain", "now"],
    do:
      act(
        assign(socket, panel: false, editing: nil),
        Agents.move(socket.assigns.id, to, String.to_existing_atom(mode))
      )

  def handle_event("model", %{"model" => model}, socket),
    do: act(assign(socket, editing: nil), Agents.set_model(socket.assigns.id, model))

  def handle_event("rename", params, socket),
    do: act(assign(socket, editing: nil), Agents.update(socket.assigns.id, params))

  # The token is shown once, here, and kept nowhere.
  def handle_event("watch_link", _params, socket) do
    case Agents.watch_link(socket.assigns.id) do
      {:ok, token} ->
        {:noreply, assign(socket, watch_url: "#{socket.assigns.origin}/watch/#{token}")}

      other ->
        act(socket, other)
    end
  end

  def handle_event("unwatch", %{"id" => link_id}, socket),
    do: act(assign(socket, watch_url: nil), Agents.unwatch(socket.assigns.id, link_id))

  def handle_event("archive", _params, socket) do
    Agents.archive(socket.assigns.id)
    {:noreply, push_navigate(socket, to: ~p"/")}
  end

  defp act(socket, :ok), do: {:noreply, socket}
  defp act(socket, {:error, text}), do: {:noreply, put_flash(socket, :error, text)}
  defp act(socket, _other), do: {:noreply, socket}

  # --- wording ---

  defp account(accounts, id), do: Enum.find(accounts, &(&1.id == id))

  defp bar_facts(assigns) do
    account = account(assigns.accounts, assigns.agent.account_id)

    [
      (account && account.name) || "no account",
      usage(account),
      assigns.model_now || assigns.agent.model,
      context(assigns.meter)
    ]
    |> Enum.filter(&(&1 not in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp upload_error(:too_large), do: "That image is larger than 8 MB."
  defp upload_error(:too_many_files), do: "Four images at most."
  defp upload_error(_), do: "That file is not an image Claude can read."

  @impl true
  def render(assigns) do
    ~H"""
    <.focus
      socket={@socket}
      me={assigns[:me]}
      current={@id}
      drop={@uploads.images.ref}
      back={~p"/"}
      back_label="All agents"
      title={@agent.name}
      facts={bar_facts(assigns)}
      flash={@flash}
    >
      <:status><.status status={@status} /></:status>
      <:action>
        <%!-- On a wide screen what this opens is the right column, always there. --%>
        <button
          type="button"
          phx-click="panel"
          aria-expanded={to_string(@panel)}
          aria-controls="panel"
          class="focus-ring inline-flex min-h-11 min-w-11 items-center justify-center text-lead xl:hidden"
          aria-label="Agent settings"
        >
          ⋯
        </button>
      </:action>
      <:under>
        <.going base={~p"/agents/#{@id}"} going={@going} />
        <div
          :if={@panel}
          id="panel"
          class="max-h-96 overflow-y-auto bg-brand-paper-shade xl:hidden dark:bg-brand-ink-raised"
        >
          <div class="mx-auto max-w-3xl">
            <.about
              at="panel"
              id={@id}
              agent={@agent}
              accounts={@accounts}
              status={@status}
              models={@models}
              model_now={@model_now}
              going={@going}
              spent={@spent}
              links={@links}
              ports={@ports}
              origin={@origin}
              watch_url={@watch_url}
              open={@open}
              editing={@editing}
            />
          </div>
        </div>
      </:under>
      <:side>
        <.about
          at="side"
          id={@id}
          agent={@agent}
          accounts={@accounts}
          status={@status}
          models={@models}
          model_now={@model_now}
          going={@going}
          spent={@spent}
          links={@links}
          ports={@ports}
          origin={@origin}
          watch_url={@watch_url}
          open={@open}
          editing={@editing}
        />
      </:side>
      <style :if={@at}>
        #<%= @at %> { outline: 2px solid transparent; outline-offset: 6px; border-radius: 12px; animation: at-flash 2.4s ease-out; }
      </style>
      <%!-- Reaching the top asks for the piece before (the Scroll hook presses
      this, and keeps the place); it can be pressed as well. --%>
      <div :if={@earlier > 0} class="flex justify-center pb-4">
        <.button id="earlier" phx-click="earlier" data-earlier>
          Show earlier ({@earlier} more)
        </.button>
      </div>
      <.items
        id="items"
        items={@streams.items}
        base={~p"/agents/#{@id}"}
        link
        accounts={@accounts}
        open={@open}
      >
        Nothing yet. Claude starts in <span class="font-mono">{@agent.folder}</span>
        when you send the first message.
      </.items>
      <:foot>
        <form
          id="composer"
          phx-hook="Composer"
          phx-change="validate"
          phx-submit="send"
          data-agent={@id}
          class="flex-none bg-brand-paper pb-safe dark:bg-brand-ink"
        >
          <div class="mx-auto max-w-3xl px-3 pt-2 md:px-6">
            <.queue :if={@queued != []} queued={@queued} />
            <div :if={@uploads.images.entries != []} class="flex flex-wrap gap-2 pb-2">
              <div :for={entry <- @uploads.images.entries} class="relative">
                <.live_img_preview entry={entry} class="h-16 w-16 rounded-lg object-cover" />
                <button
                  type="button"
                  phx-click="drop_image"
                  phx-value-ref={entry.ref}
                  class="focus-ring tap-target absolute -right-2 -top-2 h-6 w-6 rounded-full bg-neutral-900 text-meta text-white"
                  aria-label="Remove image"
                >
                  ×
                </button>
                <p
                  :for={error <- upload_errors(@uploads.images, entry)}
                  class={["text-meta", tone_class(:bad)]}
                >
                  {upload_error(error)}
                </p>
              </div>
            </div>
            <p
              :for={error <- upload_errors(@uploads.images)}
              class={["pb-2 text-meta", tone_class(:bad)]}
            >
              {upload_error(error)}
            </p>
            <%!-- One box: what is typed on top, what can be done with it underneath.
            Images can be dropped anywhere in the conversation (see `focus`). --%>
            <div class={[
              "rounded-xl focus-within:ring-2 focus-within:ring-brand-iris/40",
              inset_class()
            ]}>
              <div id="composer-box" phx-update="ignore">
                <textarea
                  name="text"
                  rows="1"
                  placeholder={
                    if @status.phase == :working,
                      do: "Message: it goes when Claude is done, or sooner if you say",
                      else: "Message"
                  }
                  enterkeyhint="send"
                  class="block max-h-60 min-h-11 w-full resize-none border-0 bg-transparent px-3 py-2.5 text-body outline-none focus:outline-none focus:ring-0"
                ></textarea>
                <%!-- Shown by the Composer hook while a send waits for the connection. --%>
                <p data-owed hidden class={["px-3 pb-1 text-meta", tone_class(:warn)]}>
                  Not connected. This sends itself when the page is back; type to take it back.
                </p>
              </div>
              <div class="flex items-center gap-1 px-1 pb-1">
                <label
                  class={[
                    "focus-ring inline-flex min-h-11 cursor-pointer items-center gap-2 rounded-lg px-2 text-meta md:min-h-9",
                    quiet_class(),
                    hover_class()
                  ]}
                  title="Attach images, or drop them here"
                >
                  <svg
                    class="h-5 w-5"
                    viewBox="0 0 20 20"
                    fill="none"
                    stroke="currentColor"
                    stroke-width="1.6"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    aria-hidden="true"
                  >
                    <path d="M14.5 9.5 9 15a3.2 3.2 0 0 1-4.5-4.5l6.4-6.4a2.1 2.1 0 0 1 3 3L7.6 13.4a1 1 0 0 1-1.5-1.5l5.4-5.4" />
                  </svg>
                  <span>Attach images</span>
                  <.live_file_input upload={@uploads.images} class="sr-only" />
                </label>
                <span class="flex-1"></span>
                <button
                  :if={@status.phase == :working}
                  type="button"
                  phx-click="interrupt"
                  class="focus-ring inline-flex min-h-11 items-center gap-2 rounded-lg px-3 text-body font-medium text-brand-rose hover:bg-rose-50 md:min-h-9 dark:text-brand-rose-bright dark:hover:bg-rose-950/40"
                  title="Stop what Claude is doing"
                >
                  <span aria-hidden="true" class="h-3 w-3 rounded-sm bg-current"></span> Stop
                </button>
                <button
                  type="submit"
                  class="focus-ring inline-flex min-h-11 items-center gap-2 rounded-lg bg-brand-iris px-3 text-body font-medium text-white hover:bg-brand-iris-deep md:min-h-9"
                  title="Send (Enter)"
                >
                  Send <span aria-hidden="true">↑</span>
                </button>
              </div>
            </div>
          </div>
        </form>
      </:foot>
    </.focus>
    """
  end

  attr :queued, :list, required: true

  # What has been typed and not yet sent, oldest first, over the message box.
  # Each goes into the conversation when Claude takes it.
  defp queue(assigns) do
    ~H"""
    <section id="queue" class="pb-2" aria-label="Waiting to send">
      <div class="flex items-center gap-2 pb-1">
        <span class={["placard mr-auto", tone_class(:warn)]}>
          Waiting to send · {length(@queued)}
        </span>
        <.button :if={length(@queued) > 1} type="button" phx-click="unsend_all">
          Remove all
        </.button>
      </div>
      <ul class="max-h-48 space-y-px overflow-y-auto">
        <li
          :for={item <- @queued}
          id={"q-#{item.n}"}
          class="flex items-center gap-2 rounded-lg bg-brand-iris-wash py-1 pl-3 pr-1 dark:bg-brand-iris-wash-dark"
        >
          <span class="min-w-0 grow truncate text-body">
            {if item.text == "", do: "Images", else: item.text}
          </span>
          <.button type="button" phx-click="send_now" phx-value-n={item.n}>Send now</.button>
          <.button type="button" phx-click="unsend" phx-value-n={item.n}>Remove</.button>
        </li>
      </ul>
    </section>
    """
  end

  attr :at, :string, required: true, doc: "where this copy is: `panel` or `side`"
  attr :id, :string, required: true
  attr :agent, :map, required: true
  attr :accounts, :list, required: true
  attr :status, :map, required: true
  attr :models, :list, required: true
  attr :model_now, :string, default: nil
  attr :going, :list, default: []
  attr :spent, :list, default: []
  attr :links, :map, default: %{}
  attr :ports, :list, default: []
  attr :origin, :string, default: ""
  attr :watch_url, :string, default: nil
  attr :open, :boolean, default: false
  attr :editing, :string, default: nil

  # About the agent and what can be done to it. The same parts are the panel
  # under the bar on a small screen and the right column on a wide one. What
  # it is comes first; what can be changed is a row each, showing what is set
  # and opening in place to change it.
  defp about(assigns) do
    day =
      Enum.filter(assigns.spent, &(is_integer(&1.at) and &1.at >= Loopyard.now() - 86_400_000))

    assigns =
      assign(assigns,
        account: account(assigns.accounts, assigns.agent.account_id),
        today: %{
          usd: day |> Enum.map(& &1.usd) |> Enum.sum(),
          tokens: day |> Enum.map(& &1.tokens) |> Enum.sum()
        }
      )

    ~H"""
    <div class="space-y-6 px-4 pt-4">
      <section>
        <.heading name={@agent.name}><.status status={@status} /></.heading>
        <p class={["flex items-center gap-2 pt-1 text-meta", quiet_class()]}>
          <.folder_icon class="h-4 w-4" />
          <span class="min-w-0 break-all font-mono">{Loopyard.Folders.tilde(@agent.folder)}</span>
        </p>
      </section>

      <section :if={@account && Accounts.windows(@account) != []}>
        <.group_label label={"Usage on " <> @account.name} flush />
        <div class="space-y-3">
          <.meter :for={window <- Accounts.windows(@account)} window={window} />
        </div>
        <p :if={@account.limits_at} class={["pt-2 text-meta", quiet_class()]}>
          As Claude last reported it, {ago(@account.limits_at)}.
        </p>
      </section>

      <section :if={@today.usd > 0}>
        <.group_label label="This agent, last 24 hours" flush />
        <.readouts items={[{"At API prices", money(@today.usd)}, {"Tokens", count(@today.tokens)}]} />
      </section>

      <section :if={@going != []}>
        <.group_label label="Running now" flush />
        <.rows>
          <%= for task <- @going do %>
            <.row navigate={~p"/agents/#{@id}/tasks/#{task.tool}"} chevron>
              <span class="block truncate">{task.description}</span>
              <span class={["block text-meta", quiet_class()]}>{task_kind(task)}</span>
            </.row>
            <.row
              :if={@links[task.tool]}
              href={link_to(@origin, @links[task.tool])}
              target="_blank"
              rel="noopener"
              tone={:link}
              small
            >
              <span class="font-mono">{link_to(@origin, @links[task.tool])}</span>
              <:trail><span aria-hidden="true">↗</span></:trail>
            </.row>
          <% end %>
        </.rows>
      </section>

      <section :if={@ports != []} id={"#{@at}-ports"}>
        <.group_label label="Ports" flush />
        <.rows>
          <.row
            :for={port <- @ports}
            href={"http://#{LoopyardWeb.PortsLive.host(@origin)}:#{port.listen}/"}
            target="_blank"
            rel="noopener"
          >
            <span class={["data block truncate", tone_class(:live)]}>
              {LoopyardWeb.PortsLive.host(@origin)}:{port.listen}
            </span>
            <span class={["block truncate text-meta", quiet_class()]}>
              {port.name || "Port #{port.port}"} · port {port.port} there
            </span>
            <:trail><span aria-hidden="true">↗</span></:trail>
          </.row>
        </.rows>
      </section>

      <section>
        <.group_label label="Settings" flush />
        <div class={box_class()}>
          <.setting row="name" label="Name" value={@agent.name} editing={@editing} at={@at}>
            <form phx-submit="rename" class="flex gap-2">
              <input type="hidden" name="group" value={@agent.group} />
              <input
                type="text"
                name="name"
                value={@agent.name}
                class={input_class()}
                aria-label="Name"
                autocomplete="off"
              />
              <.button type="submit" kind={:primary}>Save</.button>
            </form>
          </.setting>
          <.setting
            row="group"
            label="Group"
            value={@agent.group || "None"}
            editing={@editing}
            at={@at}
          >
            <form phx-submit="rename" class="flex gap-2">
              <input type="hidden" name="name" value={@agent.name} />
              <input
                type="text"
                name="group"
                value={@agent.group}
                class={input_class()}
                aria-label="Group"
                placeholder="A word to file it under"
                autocomplete="off"
              />
              <.button type="submit" kind={:primary}>Save</.button>
            </form>
          </.setting>
          <.setting
            row="account"
            label="Account"
            value={(@account && @account.name) || "None"}
            editing={@editing}
            at={@at}
          >
            <.note :if={length(@accounts) < 2}>
              <.text_link navigate={~p"/accounts"}>Add a second account</.text_link>
              to move this agent when one runs low.
            </.note>
            <ul class="space-y-3">
              <li :for={account <- @accounts} :if={account.id != @agent.account_id}>
                <p class="text-body font-medium">{account.name}</p>
                <.note small quiet class="pb-2">
                  {usage(account) || "usage not reported yet"}
                </.note>
                <.actions>
                  <.button
                    kind={:primary}
                    phx-click="move"
                    phx-value-to={account.id}
                    phx-value-mode="drain"
                  >Move here</.button>
                  <.button
                    :if={@status.phase == :working}
                    phx-click="move"
                    phx-value-to={account.id}
                    phx-value-mode="now"
                  >Move now</.button>
                </.actions>
              </li>
            </ul>
            <.note :if={@status.phase == :working and length(@accounts) > 1} small quiet class="pt-3">
              Move here asks Claude for a note of where it is first. Move now stops it as it is.
            </.note>
          </.setting>
          <.setting
            row="model"
            label="Model"
            value={model_name(@models, @agent.model, @model_now)}
            editing={@editing}
            at={@at}
          >
            <form id={"model-" <> @at} phx-change="model">
              <.choice
                label="Model"
                quiet
                name="model"
                value={@agent.model}
                options={model_choices(@models, @agent.model)}
              />
            </form>
          </.setting>
          <.setting
            row="tools"
            label="Tool output"
            value={if @open, do: "Always shown", else: "Folded"}
            editing={@editing}
            at={@at}
          >
            <form id={"open-tools-" <> @at} phx-change="open_tools">
              <.choice
                quiet
                label="Tool output, for every agent"
                name="open"
                value={to_string(@open)}
                options={[{"Folded", "false"}, {"Always shown", "true"}]}
              />
            </form>
          </.setting>
          <.setting
            row="watch"
            label="Watch links"
            value={watching(@agent.watch || [])}
            editing={if @watch_url, do: "watch", else: @editing}
            at={@at}
          >
            <.note small class="pb-3">
              A watch link lets someone follow this agent as it works, without the password. They see everything in the conversation and can press nothing.
            </.note>
            <div :if={@watch_url} class="pb-3">
              <input
                type="text"
                readonly
                id={if @at == "panel", do: "watch-url", else: "watch-url-side"}
                value={@watch_url}
                class={input_class()}
                aria-label="The new watch link"
              />
              <.note small quiet class="pt-1">
                Copy it now. It is not kept, so it cannot be shown again.
              </.note>
            </div>
            <ul class="space-y-2 pb-3">
              <li :for={link <- @agent.watch || []} class="flex items-center gap-3">
                <p class="min-w-0 flex-1 text-body">Made {ago(link["at"])}</p>
                <.button phx-click="unwatch" phx-value-id={link["id"]}>End it</.button>
              </li>
            </ul>
            <.button phx-click="watch_link">Make a watch link</.button>
          </.setting>
        </div>
      </section>

      <%!-- What is seldom wanted is a step away: the process, stopping it, archiving. --%>
      <section class="pb-6">
        <.rows>
          <.row navigate={"/agents/#{@id}/process"} chevron id={"process-row-" <> @at}>
            <span class={quiet_class()}>Process</span>
            <:trail>
              <span class="font-medium">
                {if @status.phase == :idle, do: "Not running", else: "Running"}
              </span>
            </:trail>
          </.row>
        </.rows>
      </section>
    </div>
    """
  end

  defp watching([]), do: "None"
  defp watching([_]), do: "1 link"
  defp watching(links), do: "#{length(links)} links"

  defp model_name(models, set, now) do
    cond do
      set in [nil, ""] and is_binary(now) and now != "" -> "Default (#{now})"
      set in [nil, ""] -> "Claude's default"
      model = Enum.find(models, &(&1.value == set)) -> model.name
      true -> set
    end
  end

  # Claude's own list once it is running; before that, the short list an
  # agent is made with.
  defp model_choices([], current) do
    known = LoopyardWeb.AgentsLive.models()

    if current in [nil, ""] or Enum.any?(known, &(elem(&1, 1) == current)),
      do: known,
      else: known ++ [{current, current}]
  end

  defp model_choices(models, current),
    do:
      [{"Claude's default", ""}] ++
        for(m <- model_options(models, current), do: {m.name, m.value})

  # The models Claude listed, plus the agent's own if it is not among them.
  defp model_options(models, current) do
    if current in [nil, ""] or Enum.any?(models, &(&1.value == current)),
      do: models,
      else: models ++ [%{value: current, name: current, description: nil}]
  end
end
