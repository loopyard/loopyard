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

  alias Loopyard.{Accounts, Agents, Artifacts}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Agents.subscribe()
          Accounts.subscribe()
        end

        view = Agents.view(id)

        socket =
          socket
          |> assign(id: id, panel: false, accounts: Accounts.list(), watch_url: nil, origin: "")
          |> assign(open: Loopyard.Settings.get("open_tools", false))
          |> others()
          |> summary(view)
          |> stream_configure(:items, dom_id: &dom_id/1)
          |> stream(:items, view.items)
          |> allow_upload(:images,
            accept: ~w(.png .jpg .jpeg .gif .webp),
            max_entries: 4,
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
  def handle_params(_params, uri, socket) do
    %URI{scheme: scheme, authority: authority} = URI.parse(uri)
    {:noreply, assign(socket, origin: "#{scheme}://#{authority}")}
  end

  # The other agents, for the left column.
  defp others(socket) do
    agents = Agents.list()
    assign(socket, agents: agents, statuses: Map.new(agents, &{&1.id, Agents.status(&1)}))
  end

  defp summary(socket, view) do
    assign(socket,
      agent: view.agent,
      status: view.status,
      meter: view.meter,
      models: view.models,
      model_now: view.model_now,
      going: view.going,
      # A window left open says what its agent is doing in its tab.
      page_title: "#{view.agent.name} · #{view.status |> status_words() |> elem(0)}"
    )
  end

  # --- from the agent ---

  @impl true
  def handle_info({:agent_items, _id, items}, socket),
    do: {:noreply, Enum.reduce(items, socket, &stream_insert(&2, :items, &1))}

  def handle_info({:agent_view, id}, socket) do
    case Agents.summary(id) do
      %{agent: _} = view -> {:noreply, summary(socket, view)}
      _ -> {:noreply, push_navigate(socket, to: ~p"/")}
    end
  end

  def handle_info({:agent_status, id, status}, socket),
    do: {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}

  def handle_info({:agents, :changed}, socket), do: {:noreply, others(socket)}

  def handle_info({:accounts, _}, socket),
    do: {:noreply, assign(socket, accounts: Accounts.list())}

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
     |> stream(:items, Agents.view(socket.assigns.id).items, reset: true)}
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
      Agents.send_message(socket.assigns.id, text, images)
      {:noreply, push_event(socket, "sent", %{})}
    end
  end

  def handle_event("interrupt", _params, socket),
    do: act(socket, Agents.interrupt(socket.assigns.id))

  def handle_event("stop", _params, socket),
    do: act(assign(socket, panel: false), Agents.stop(socket.assigns.id))

  def handle_event("panel", _params, socket), do: {:noreply, update(socket, :panel, &(not &1))}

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
        assign(socket, panel: false),
        Agents.move(socket.assigns.id, to, String.to_existing_atom(mode))
      )

  def handle_event("model", %{"model" => model}, socket),
    do: act(socket, Agents.set_model(socket.assigns.id, model))

  def handle_event("rename", params, socket),
    do: act(assign(socket, panel: false), Agents.update(socket.assigns.id, params))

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

  defp facts(assigns) do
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
      back={~p"/"}
      back_label="All agents"
      title={@agent.name}
      facts={facts(assigns)}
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
          class="max-h-96 overflow-y-auto border-t border-black/10 bg-brand-paper-shade xl:hidden dark:border-white/10 dark:bg-brand-ink-raised"
        >
          <div class="mx-auto max-w-3xl px-3 pb-6">
            <.about
              at="panel"
              agent={@agent}
              accounts={@accounts}
              status={@status}
              models={@models}
              watch_url={@watch_url}
              open={@open}
            />
          </div>
        </div>
      </:under>
      <:rail><.agents_rail agents={@agents} statuses={@statuses} current={@id} /></:rail>
      <:side>
        <div class="px-2 pb-6">
          <div class="flex min-h-14 flex-col justify-center px-3">
            <p class="flex items-center gap-2">
              <span class="truncate text-body font-semibold">{@agent.name}</span>
              <.status status={@status} />
            </p>
          </div>
          <.about
            at="side"
            agent={@agent}
            accounts={@accounts}
            status={@status}
            models={@models}
            watch_url={@watch_url}
            open={@open}
          />
        </div>
      </:side>
      <.items
        id="items"
        items={@streams.items}
        base={~p"/agents/#{@id}"}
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
          class="flex-none border-t border-black/10 bg-brand-paper pb-safe dark:border-white/10 dark:bg-brand-ink"
        >
          <div class="mx-auto max-w-3xl px-3 pt-2">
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
                  class="text-meta text-brand-rose"
                >
                  {upload_error(error)}
                </p>
              </div>
            </div>
            <p
              :for={error <- upload_errors(@uploads.images)}
              class="pb-2 text-meta text-brand-rose"
            >
              {upload_error(error)}
            </p>
            <div class="flex items-end gap-2">
              <label
                class="focus-ring inline-flex min-h-11 min-w-11 cursor-pointer items-center justify-center rounded-lg border border-black/15 text-lead dark:border-white/20"
                aria-label="Attach an image"
              >
                ＋<.live_file_input upload={@uploads.images} class="sr-only" />
              </label>
              <div id="composer-box" phx-update="ignore" class="min-w-0 flex-1">
                <textarea
                  name="text"
                  rows="1"
                  placeholder="Message"
                  enterkeyhint="send"
                  class="focus-ring block max-h-60 min-h-11 w-full resize-none rounded-lg border border-black/15 bg-white px-3 py-2.5 text-body dark:border-white/20 dark:bg-brand-ink-raised"
                ></textarea>
              </div>
              <.button :if={@status.phase == :working} phx-click="interrupt">Stop</.button>
              <.button type="submit" kind={:primary}>Send</.button>
            </div>
          </div>
        </form>
      </:foot>
    </.focus>
    """
  end

  attr :at, :string, required: true, doc: "where this copy is: `panel` or `side`"
  attr :agent, :map, required: true
  attr :accounts, :list, required: true
  attr :status, :map, required: true
  attr :models, :list, required: true
  attr :watch_url, :string, default: nil
  attr :open, :boolean, default: false

  # About the agent and what can be done to it. The same parts are the panel
  # under the bar on a small screen and the right column on a wide one.
  defp about(assigns) do
    ~H"""
    <div>
      <section class="pt-4">
        <.group_label label="Working in" />
        <p class="break-all px-3 font-mono text-meta text-neutral-600 dark:text-neutral-300">
          {@agent.folder}
        </p>
      </section>

      <section class="pt-8">
        <form id={"open-tools-" <> @at} phx-change="open_tools" class="px-3">
          <.choice
            label="Tool output"
            name="open"
            value={to_string(@open)}
            options={[{"Folded", "false"}, {"Always shown", "true"}]}
          />
        </form>
      </section>

      <section class="pt-8">
        <.group_label label="Continue on another account" />
        <p :if={length(@accounts) < 2} class="px-3 text-body text-neutral-600 dark:text-neutral-300">
          <.link navigate={~p"/accounts"} class="underline">Add a second account</.link>
          to move an agent when one runs low.
        </p>
        <ul class="space-y-px">
          <li
            :for={account <- @accounts}
            :if={account.id != @agent.account_id}
            class="flex min-h-row items-center gap-3 px-3 py-1"
          >
            <div class="min-w-0 flex-1">
              <p class="truncate text-body">{account.name}</p>
              <p class="text-meta text-neutral-500 dark:text-neutral-400">
                {usage(account) || "usage not reported yet"}
              </p>
            </div>
            <.button
              :if={@status.phase == :working}
              phx-click="move"
              phx-value-to={account.id}
              phx-value-mode="now"
            >Move now</.button>
            <.button
              kind={:primary}
              phx-click="move"
              phx-value-to={account.id}
              phx-value-mode="drain"
            >Move</.button>
          </li>
        </ul>
        <p
          :if={@status.phase == :working and length(@accounts) > 1}
          class="px-3 pt-2 text-meta text-neutral-500 dark:text-neutral-400"
        >
          Move asks Claude for a note of where it is first. Move now stops it as it is.
        </p>
      </section>

      <section class="pt-8">
        <.group_label label="Model" />
        <form id={"model-" <> @at} phx-change="model" class="px-3">
          <select name="model" class={input_class()} aria-label="Model">
            <option value="" selected={@agent.model in [nil, ""]}>Claude's default</option>
            <option
              :for={model <- model_options(@models, @agent.model)}
              value={model.value}
              selected={@agent.model == model.value}
            >
              {model.name}{if model.description, do: " — " <> model.description}
            </option>
          </select>
        </form>
      </section>

      <section class="pt-8">
        <.group_label label="Name and group" />
        <form phx-submit="rename" class="space-y-3 px-3">
          <input
            type="text"
            name="name"
            value={@agent.name}
            class={input_class()}
            aria-label="Name"
            autocomplete="off"
          />
          <input
            type="text"
            name="group"
            value={@agent.group}
            class={input_class()}
            aria-label="Group"
            placeholder="Group (optional)"
            autocomplete="off"
          />
          <.button type="submit">Save</.button>
        </form>
      </section>

      <section class="pt-8">
        <.group_label label="Watch links" />
        <p class="px-3 pb-3 text-body text-neutral-600 dark:text-neutral-300">
          A watch link lets someone follow this agent, its sub-agents and its background commands as they happen, without the password. They see everything in the conversation and can press nothing.
        </p>
        <div :if={@watch_url} class="px-3 pb-3">
          <input
            type="text"
            readonly
            id={if @at == "panel", do: "watch-url", else: "watch-url-side"}
            value={@watch_url}
            class={input_class()}
            aria-label="The new watch link"
          />
          <p class="pt-1 text-meta text-neutral-500 dark:text-neutral-400">
            Copy it now. It is not kept, so it cannot be shown again.
          </p>
        </div>
        <ul class="space-y-px">
          <li
            :for={link <- @agent.watch || []}
            class="flex min-h-row items-center gap-3 px-3 py-1"
          >
            <p class="min-w-0 flex-1 text-body">A link made {ago(link["at"])}</p>
            <.button phx-click="unwatch" phx-value-id={link["id"]}>End it</.button>
          </li>
        </ul>
        <div class="px-3 pt-3">
          <.button phx-click="watch_link">Make a watch link</.button>
        </div>
      </section>

      <section class="pt-8">
        <.group_label label="Process" />
        <div class="flex gap-3 px-3">
          <.button :if={@status.phase != :idle} phx-click="stop">Stop the process</.button>
          <.button
            kind={:danger}
            phx-click="archive"
            data-confirm={"Archive #{@agent.name}? Its process is stopped and it leaves the list."}
          >Archive</.button>
        </div>
      </section>
    </div>
    """
  end

  # The models Claude listed, plus the agent's own if it is not among them.
  defp model_options(models, current) do
    if current in [nil, ""] or Enum.any?(models, &(&1.value == current)),
      do: models,
      else: models ++ [%{value: current, name: current, description: nil}]
  end
end
