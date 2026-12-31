defmodule LoopyardWeb.Chat do
  @moduledoc """
  How each item of a conversation is drawn (see `Loopyard.Transcript` for the
  kinds). Screenshots are never hidden inside a collapsed row: an image is
  shown where it happened, full width, and opens at full size on a tap.
  """
  use LoopyardWeb, :html

  import LoopyardWeb.Chat.Book, only: [step_icon: 1, kind_icon: 1]

  alias LoopyardWeb.Chat.{Book, Stack, Tools}

  attr :id, :string, required: true
  attr :items, :any, required: true, doc: "a LiveView stream of items"
  attr :base, :string, required: true, doc: "the address everything here hangs off"
  attr :watching, :boolean, default: false, doc: "show, with nothing to press"
  attr :accounts, :list, default: []
  attr :link, :boolean, default: false, doc: "each message and command links to itself"

  attr :there, :any, default: nil, doc: "where the agent's localhost is: see `Markdown.to_html/2`"

  attr :pictures, :string,
    default: nil,
    doc:
      "how the native app opens a picture: `preview` where it shows files itself (Quick Look), `window` for a window on the picture's page; nothing in a browser, where a picture links to its file, as any web page links an image"

  slot :inner_block, doc: "what to say while there is nothing"

  @doc "A run of items, newest last, kept up to date in place."
  def items(assigns) do
    ~H"""
    <div id={@id} phx-update="stream" class="space-y-mid">
      <p
        id={@id <> "-empty"}
        class={["hidden text-body only:block", quiet_class()]}
      >
        {render_slot(@inner_block)}
      </p>
      <%!-- A message taken back before it was sent keeps its place, unseen. --%>
      <%!-- `data-kind` lets the stylesheet space a turn: room over a person's message. --%>
      <div
        :for={{dom_id, item} <- @items}
        id={dom_id}
        hidden={item[:gone] || item[:folded]}
        data-kind={item.kind}
        data-rewind-start={item[:rewind_ask] && ""}
      >
        <.rewind_here :if={item[:rewind_ask]} item={item} />
        <.item
          item={item}
          base={@base}
          watching={@watching}
          accounts={@accounts}
          there={@there}
          pictures={@pictures}
          at={@link && "#{@base}/items/#{String.replace_prefix(dom_id, "i-", "")}"}
        />
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :items, :any, required: true, doc: "a LiveView stream of items, held by `Chat.Window`"
  attr :earlier, :integer, required: true, doc: "how many items are above the page"
  attr :later, :integer, required: true, doc: "how many items are below it"
  attr :base, :string, required: true
  attr :watching, :boolean, default: false
  attr :accounts, :list, default: []
  attr :link, :boolean, default: false
  attr :there, :any, default: nil
  attr :pictures, :string, default: nil
  slot :inner_block, doc: "what to say while there is nothing"

  @doc """
  The part of a conversation a page holds (`Chat.Window`), between the
  lines that say how much is past either end of it. The agent's page and a
  watch link's draw it so. Inside `UI.Frame.focus/1` the `Scroll` hook
  presses those lines as they come near, follows the end as items arrive,
  and shows the arrow back to the latest once the reader leaves it.
  """
  def conversation(assigns) do
    ~H"""
    <%!-- Reaching the top asks for the piece before (the Scroll hook presses
    this, and keeps the place); it can be pressed as well. --%>
    <.more :if={@earlier > 0} id="earlier" count={@earlier} way="earlier" />
    <.items
      id={@id}
      items={@items}
      base={@base}
      watching={@watching}
      accounts={@accounts}
      link={@link}
      there={@there}
      pictures={@pictures}
    >
      {render_slot(@inner_block)}
    </.items>
    <%!-- The page stops short of the end: reaching the bottom asks for the
    piece after (the Scroll hook presses this); the arrow to the latest
    goes to the end itself. --%>
    <.more :if={@later > 0} id="later" count={@later} way="later" />
    """
  end

  attr :id, :string, required: true
  attr :count, :integer, required: true
  attr :way, :string, required: true, doc: "\"earlier\" or \"later\""

  # Where the page stops short of the conversation: a quiet line across it,
  # what is past it in the middle. It loads by itself as it comes near (the
  # Scroll hook presses it), so it is mostly passed by: no button's fill,
  # only a tint when pointed at.
  defp more(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-click={@way}
      data-earlier={@way == "earlier"}
      data-later={@way == "later"}
      class={[
        "focus-ring group flex w-full items-center gap-mid rounded-full py-near text-meta",
        quiet_class(),
        if(@way == "earlier", do: "mb-mid", else: "mt-mid")
      ]}
    >
      <span class="h-px flex-1 bg-black/10 dark:bg-white/10" aria-hidden="true"></span>
      <span class="flex items-center gap-minor rounded-full px-mid py-minor transition-colors group-hover:bg-black/5 group-hover:text-neutral-900 dark:group-hover:bg-white/10 dark:group-hover:text-neutral-100">
        <.line_icon name={if @way == "earlier", do: :up, else: :down} class="h-3.5 w-3.5" weight="2" />
        {@count} {@way}
      </span>
      <span class="h-px flex-1 bg-black/10 dark:bg-white/10" aria-hidden="true"></span>
    </button>
    """
  end

  attr :item, :map, required: true

  # A rewind being looked at, in the conversation at the point it goes back
  # to: the page opens there, above the message, and says what happens;
  # what would go is grey under it (app.css), to scroll through.
  defp rewind_here(assigns) do
    ~H"""
    <section
      id="rewind-here"
      class="rewind-here flex flex-wrap items-center gap-x-mid gap-y-near pb-mid"
      aria-label="Rewind"
      phx-window-keydown="rewind_cancel"
      phx-key="escape"
    >
      <%!-- Two short lines: what this is, and what goes. On a phone the
      buttons take a row of their own under them, so the words are not
      squeezed into a column beside them. --%>
      <div class="min-w-0 basis-full md:flex-1 md:basis-auto">
        <p class="text-body font-semibold">Rewind to here</p>
        <p class={["text-meta", quiet_class()]}>
          The striped part goes:
          <span class={rewind_big?(@item.rewind_ask) && ["font-semibold", tone_class(:warn)]}>
            {rewind_count(@item.rewind_ask)}
          </span>
        </p>
      </div>
      <div class="flex flex-none gap-near max-md:ml-auto">
        <button type="button" phx-click="rewind_cancel" class={button_class(:quiet)}>
          Cancel
        </button>
        <button
          type="button"
          phx-click="rewind"
          phx-value-n={@item.n}
          data-rewind-confirm={@item.n}
          class={button_class(:caution)}
        >
          {if @item.rewind_ask.working, do: "Stop and rewind", else: "Rewind"}
        </button>
      </div>
    </section>
    """
  end

  # How much goes, in a few words: messages, then time, then files changed
  # since (which stay changed on disk).
  defp rewind_count(scope) do
    age = scope[:since] && rewind_age(scope.since)

    [
      plural(scope.yours, "message"),
      age && age >= 60 && rewind_span(age) <> " of work",
      scope.files != [] && plural(length(scope.files), "changed file") <> " stay changed"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp plural(1, word), do: "1 " <> word
  defp plural(n, word), do: "#{n} #{word}s"

  # Past any of these, a rewind is big enough to say so: the conversation
  # left behind and the files on disk have drifted apart.
  @big_yours 5
  @big_steps 30
  @big_files 10
  @big_age_s 30 * 60

  defp rewind_big?(scope) do
    age = scope[:since] && rewind_age(scope.since)

    scope.yours >= @big_yours or scope.steps >= @big_steps or
      length(scope.files) >= @big_files or (age != nil and age >= @big_age_s)
  end

  defp rewind_age(ms) when is_integer(ms), do: div(Loopyard.now() - ms, 1000)
  defp rewind_age(%DateTime{} = t), do: DateTime.diff(DateTime.utc_now(), t)
  defp rewind_age(_), do: nil

  defp rewind_span(s) when s < 3600, do: "#{div(s, 60)} min"
  defp rewind_span(s) when s < 7200, do: "1 hour"
  defp rewind_span(s) when s < 86_400, do: "#{div(s, 3600)} hours"
  defp rewind_span(s), do: "#{div(s, 86_400)} days"

  defdelegate in_conversation?(item), to: Loopyard.Inference.Tasks

  @doc "The id an item takes in the page."
  def dom_id(%{id: id}), do: "i-" <> String.replace(id, ~r/[^A-Za-z0-9_-]/, "-")

  # A paste can still be queued or on screen after hundreds of new steps.
  # User messages have a reversible key, so fetch just the one being opened.
  def find_item(agent, "u-" <> n) do
    case Loopyard.Agents.item(agent, "u:" <> n) do
      %{gone: true} -> nil
      item -> item
    end
  end

  def find_item(agent, key),
    do: Enum.find(Loopyard.Agents.view(agent).items, &(dom_id(&1) == "i-" <> key))

  attr :state, :string, required: true, values: ~w(sending queued sent)
  attr :rest, :global
  slot :inner_block, required: true

  def turn_card(assigns) do
    ~H"""
    <div
      data-turn-card={@state}
      class="relative min-w-0 rounded-2xl rounded-br-lg bg-brand-iris-wash/50 px-mid py-mid text-body dark:bg-brand-iris-wash-faint-dark"
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :item, :map, required: true
  attr :base, :string, required: true
  attr :pictures, :string, default: nil
  attr :at, :string, default: nil, doc: "link to the original when the chat shows a preview"

  def turn_content(assigns) do
    assigns =
      assigns
      |> assign(:excerpt, assigns.at && excerpt(assigns.item.text))
      |> assign(:about, Enum.filter(assigns.item.images, &(&1[:about] == true)))

    ~H"""
    <%!-- Written at a picture of the conversation: the picture first, small,
    as what the words under it are about. --%>
    <div :if={@about != []} data-about class="pb-near">
      <p class={["text-meta", quiet_class()]}>About this picture</p>
      <.images
        id={dom_id(@item) <> "-about"}
        images={@about}
        base={@base}
        shell={@pictures}
        thumbs
      />
    </div>
    <.turn_excerpt
      :if={@excerpt}
      id={dom_id(@item) <> "-excerpt"}
      at={@at}
      text={@excerpt.text}
      label={@excerpt.label}
    />
    <p
      :if={!@excerpt && @item.text != ""}
      class="whitespace-pre-wrap break-words text-body"
      phx-no-format
    >{@item.text}</p>
    <.images
      id={dom_id(@item) <> "-pictures"}
      images={Enum.reject(@item.images, &(&1[:about] == true))}
      base={@base}
      shell={@pictures}
    />
    <.files
      files={@item[:files] || []}
      base={@base}
      preview={@pictures in ["preview", "preview-reply"]}
    />
    """
  end

  # Bound the page even for one enormous line. Only Show all asks for the
  # original, using the same plain text as Copy on the message's own page.
  @preview_lines 6
  @preview_chars 480
  defp excerpt(text) do
    head = String.slice(text, 0, @preview_chars)
    lines = String.split(head, "\n", parts: @preview_lines + 1)

    if head != text or length(lines) > @preview_lines do
      count = Enum.count(String.splitter(text, "\n"))

      label =
        if count > @preview_lines,
          do: "Show all #{thousands(count)} lines",
          else: "Show full message"

      %{text: lines |> Enum.take(@preview_lines) |> Enum.join("\n"), label: label}
    end
  end

  attr :id, :string, default: nil
  attr :at, :string, default: nil
  attr :text, :string, default: ""
  attr :label, :string, default: "Show full message"

  def turn_excerpt(assigns) do
    assigns = assign(assigns, preview_lines: @preview_lines, preview_chars: @preview_chars)

    ~H"""
    <div
      id={@id}
      phx-update={@id && "ignore"}
      class="flex min-w-0 flex-col-reverse"
      data-turn-excerpt
      data-preview-lines={is_nil(@id) && @preview_lines}
      data-preview-chars={is_nil(@id) && @preview_chars}
    >
      <details
        class="peer group/turn"
        data-turn-raw={@at && @at <> "/raw"}
        hidden
        phx-mounted={@at && Phoenix.LiveView.JS.remove_attribute("hidden")}
      >
        <summary class={["list-none", disclosure_class()]} aria-label={@label}>
          <span aria-hidden="true" data-show-text>{@label}</span>
          <.line_icon name={:down} class="h-3.5 w-3.5 group-open/turn:rotate-180" weight="2" />
        </summary>
        <p data-full-text class="whitespace-pre-wrap break-words"></p>
        <button type="button" data-collapse-turn class={disclosure_class()}>
          Show less <.line_icon name={:down} class="h-3.5 w-3.5 rotate-180" weight="2" />
        </button>
      </details>
      <%!-- Until the chat connects, the message has a page of its own. --%>
      <a :if={@at} href={@at} class={[disclosure_class(), "peer-[:not([hidden])]:hidden"]}>
        {@label}
      </a>
      <p
        data-send-text
        class="line-clamp-6 whitespace-pre-wrap break-words peer-open:hidden"
        phx-no-format
      >{@text}</p>
    </div>
    """
  end

  defp disclosure_class do
    "focus-ring flex min-h-11 w-fit cursor-pointer items-center gap-minor text-meta font-medium text-brand-iris dark:text-brand-iris-bright"
  end

  attr :item, :map, required: true
  attr :base, :string, required: true
  attr :watching, :boolean, default: false
  attr :accounts, :list, default: []
  attr :at, :any, default: nil, doc: "this item's own address, when it is to link to itself"
  attr :there, :any, default: nil, doc: "where the agent's localhost is: see `Markdown.to_html/2`"

  attr :pictures, :string,
    default: nil,
    doc: "how the native app opens a picture; nothing in a browser"

  attr :scope, :string, default: "c", doc: "where on the page it is drawn, for ids of its own"

  def item(%{item: %{kind: :user}} = assigns) do
    ~H"""
    <.turn_card state={if @item[:waiting], do: "queued", else: "sent"} data-turn-stamp={@item[:stamp]}>
      <div :if={@item[:by] || @item[:sender] || @at} class="flex items-center gap-near pb-minor">
        <% name =
          if @item[:sender],
            do: "Agent · " <> @item.sender["name"],
            else: @item[:by] && author(@item.by) %>
        <p :if={name} class="placard min-w-0 truncate" title={name}>
          {name}
        </p>
        <div :if={@at} class="-my-minor -mr-near ml-auto flex flex-none">
          <%!-- Take this message back, and all after it: for a message sent
        to the wrong agent, or a turn that went wrong. Quiet until wanted. --%>
          <%!-- Pressed, the conversation opens above this message to say what
        a rewind does, with Cancel and Rewind, and this message and
        everything after it go grey where they stand (`rewind_here`). --%>
          <button
            :if={@item[:before] && !@item[:waiting]}
            type="button"
            phx-click="rewind_ask"
            phx-value-n={@item.n}
            aria-label="Rewind to before this message"
            title="Rewind to before this message"
            data-rewind={@item.n}
            class={[
              "focus-ring tap-target inline-flex h-8 w-8 flex-none items-center justify-center",
              "text-neutral-400 hover:text-brand-iris dark:text-neutral-500 dark:hover:text-brand-iris-bright"
            ]}
          >
            <.line_icon name={:reply} class="h-3.5 w-3.5" weight="2.25" />
          </button>
          <.permalink to={@at} what="message" class="h-8" />
        </div>
      </div>
      <.turn_content item={@item} base={@base} pictures={@pictures} at={@at || nil} />
      <%!-- Not with Claude yet: it goes when the turn ends, unless taken back. --%>
      <div :if={@item[:waiting]} class="flex flex-wrap items-center gap-near pt-near">
        <span class={["placard mr-auto", tone_class(:warn)]}>Waiting to send</span>
        <.button :if={@at} phx-click="send_now" phx-value-n={@item.n}>Send now</.button>
        <.button :if={@at} phx-click="unsend" phx-value-n={@item.n}>Remove</.button>
      </div>
    </.turn_card>
    """
  end

  def item(%{item: %{kind: :plan}} = assigns) do
    steps = assigns.item.steps
    done = Enum.count(steps, &(elem(&1, 1) == "completed"))
    assigns = assign(assigns, completed: done, count: length(steps))

    ~H"""
    <section aria-label="Plan" class="min-w-0 space-y-near text-body">
      <p class={["text-meta font-medium", quiet_class()]}>Plan · {@completed} of {@count} done</p>
      <Tools.checklist todos={@item.steps} />
    </section>
    """
  end

  def item(%{item: %{kind: :text}} = assigns) do
    ~H"""
    <div class={["markdown-body min-w-0 break-words", nested(@item)]}>
      {Loopyard.Markdown.to_html(@item.text, @there)}
    </div>
    """
  end

  # A thought is said, quietly, where it was had. (Summarised, it is one of
  # the steps a run's line counts.)
  def item(%{item: %{kind: :thinking}} = assigns) do
    ~H"""
    <p
      class={["whitespace-pre-wrap break-words text-meta", quiet_class(), nested(@item)]}
      phx-no-format
    >{@item.text}</p>
    """
  end

  # A run of steps as one line (`Chat.Stack`): what was done, counted, and
  # what is running now. With an address it opens the turn the run is in,
  # where each step is. A picture a step made is still shown where it
  # happened, and a sub-agent or background command keeps its way in.
  def item(%{item: %{kind: :stack}} = assigns) do
    tasks = Enum.filter(assigns.item.steps, &(&1.task && &1.task[:shown] != false))

    assigns =
      assign(assigns,
        to: assigns[:at] && "#{assigns.base}/turns/#{assigns.item.key}",
        tasks: tasks,
        # A step that is a task has its task's row instead.
        running:
          Enum.filter(
            assigns.item.steps,
            &(&1.status == :running and is_binary(&1.tool) and &1 not in tasks)
          )
      )

    ~H"""
    <div>
      <.step_row
        icon={if Stack.status(@item) == :running, do: :steps, else: stack_icon(Stack.status(@item))}
        live={Stack.status(@item) == :running}
        tone={stack_tone(Stack.status(@item))}
        to={@to}
      >
        <span class={["min-w-0 truncate", quiet_class()]}>{Stack.summary(@item)}</span>
      </.step_row>
      <%!-- What is running now, once it has run a moment (`shows-late`,
      app.css): a command over in a blink never draws a line that comes and
      goes, nudging what is under it. Keyed by step, so each waits anew. --%>
      <%!-- The rows that come and go, in one box of their own, so the
      pictures after them are never moved as they do. --%>
      <div id={dom_id(@item) <> "-going"}>
        <div :for={step <- @running} id={"now-#{step.id}"} class="shows-late">
          <.step_row
            icon={kind_icon(step.name)}
            live
            to={@to && "#{@base}/items/#{String.replace_prefix(dom_id(step), "i-", "")}"}
          >
            <span class="flex-none font-medium">{step.name}</span>
            <span class={["min-w-0 flex-1 truncate", quiet_class(), step.literal && "literal"]}>
              {step.gist}
            </span>
          </.step_row>
        </div>
        <.task_row :for={step <- @tasks} id={step.id} task={step.task} base={@base} />
      </div>
      <%!-- What the steps made, together: one grid, not a picture a step. --%>
      <.images
        id={dom_id(@item) <> "-pictures"}
        images={Enum.flat_map(@item.steps, & &1.images)}
        base={@base}
        shell={@pictures}
      />
    </div>
    """
  end

  # A step, drawn the one way a step is (`Chat.Book`): a line saying what
  # it was, then what it did, written out with no box around it. Then the
  # way into a sub-agent or a command left running, and what it made.
  def item(%{item: %{kind: :tool}} = assigns) do
    ~H"""
    <div class={nested(@item)}>
      <Book.tool item={@item} at={assigns[:at]} />
      <.task_row
        :if={@item.task && @item.task[:shown] != false}
        id={@item.id}
        task={@item.task}
        base={@base}
      />
      <.images id={dom_id(@item) <> "-pictures"} images={@item.images} base={@base} shell={@pictures} />
    </div>
    """
  end

  # Someone following along sees what is being asked, with nothing to press.
  def item(%{item: %{kind: kind, status: :open}, watching: true} = assigns)
      when kind in [:question, :permission] do
    ~H"""
    <div class={ask_class()}>
      <p class={["placard", tone_class(:ask)]}>
        {if @item[:answer_in_chat], do: "Waiting on you", else: "Waiting for its owner"}
      </p>
      <p :for={question <- @item[:questions] || []} class="pt-minor text-body">
        {question["question"]}
      </p>
      <p :if={@item.kind == :permission} class="pt-minor text-body">
        {@item[:harness] || "The agent"} wants to use {@item.tool}<span :if={@item.description}>: {@item.description}</span>
      </p>
      <.link
        :if={@item[:answer_in_chat]}
        navigate={@base <> "?at=" <> String.replace_prefix(dom_id(@item),"i-","")}
        class={button_class()}
      >Answer in chat</.link>
    </div>
    """
  end

  def item(%{item: %{kind: :question, status: :open}} = assigns) do
    ~H"""
    <form
      phx-submit="answer_question"
      class={ask_class()}
      id={"form-" <> @item.request_id}
    >
      <input type="hidden" name="request_id" value={@item.request_id} />
      <fieldset
        :for={{question, index} <- Enum.with_index(@item.questions)}
        class="mt-major first-of-type:mt-0"
      >
        <input type="hidden" name={"text[#{index}]"} value={question["question"]} />
        <legend class="pb-near">
          <span
            :if={question["header"]}
            class={["placard block", tone_class(:ask)]}
          >{question["header"]}</span>
          <span class="block text-body font-semibold">{question["question"]}</span>
        </legend>
        <label
          :for={option <- List.wrap(question["options"])}
          class={[
            "flex min-h-11 cursor-pointer items-start gap-mid rounded-lg px-near py-near",
            hover_class()
          ]}
        >
          <input
            type={if question["multiSelect"], do: "checkbox", else: "radio"}
            name={"choice[#{index}][]"}
            value={option["label"]}
            class="mt-minor h-dot w-dot flex-none accent-brand-flame dark:accent-brand-flame-bright"
          />
          <span class="min-w-0">
            <span class="block text-body">{option["label"]}</span>
            <span
              :if={option["description"]}
              class={["block text-meta", quiet_class()]}
            >{option["description"]}</span>
          </span>
        </label>
        <input
          type="text"
          name={"other[#{index}]"}
          placeholder="Or say something else"
          class={[input_class(), "mt-near"]}
          autocomplete="off"
        />
      </fieldset>
      <div class="flex flex-wrap items-center gap-x-mid gap-y-near pt-major">
        <.button type="submit" kind={:ask}>Send answer</.button>
        <p :if={@item[:blank]} role="alert" class={["text-meta", tone_class(:ask)]}>
          Pick an answer or type one first.
        </p>
        <p :if={!@item[:blank] and length(@item.questions) > 1} class={["text-meta", quiet_class()]}>
          Any you leave blank are left to the agent.
        </p>
      </div>
    </form>
    """
  end

  def item(%{item: %{kind: :question}} = assigns) do
    ~H"""
    <div class={["rounded-xl px-mid py-mid", surface_class()]}>
      <p :for={question <- @item.questions} class="text-body">
        <span class={quiet_class()}>{question["question"]}</span>
        <span>{@item.answers[question["question"]] || closed(@item.status)}</span>
      </p>
    </div>
    """
  end

  # Something handed to another agent: who it goes to and every word of it,
  # as the person would read it, and nothing goes until they say so.
  def item(%{item: %{kind: :permission, messaging: module}} = assigns) when not is_nil(module) do
    ~H"""
    <div
      class={if(@item.status == :open, do: ask_class(), else: ["rounded-xl p-mid", surface_class()])}
      data-handoff
    >
      <p class="text-body font-semibold">
        {@item[:harness] || "The agent"} wants to send a message to another agent
      </p>
      <%!-- Whom: the name the other Claude session goes by on this computer. --%>
      <p :if={@item.status != :open or @watching} class="pt-minor text-body">
        <span class={quiet_class()}>To</span>
        <span class="font-semibold">{handoff_to(@item)}</span>
      </p>
      <%!-- Still waiting: whom it goes to is the person's to change, from
      every agent here, before it goes. --%>
      <div
        :if={@item.status == :open and not @watching}
        class="flex items-center gap-minor pt-minor text-body"
      >
        <span class={quiet_class()}>To</span>
        <button
          type="button"
          id={"to-" <> @item.request_id}
          aria-haspopup="menu"
          popovertarget={"to-menu-" <> @item.request_id}
          style={"anchor-name: --to-menu-" <> @item.request_id}
          class={[
            "focus-ring -mx-minor flex min-h-11 items-center gap-minor rounded-lg px-minor",
            hover_class()
          ]}
        >
          <span class="font-semibold">{handoff_to(@item)}</span>
          <.line_icon name={:down} class="h-3.5 w-3.5" weight="2" />
        </button>
        <.panel_popover id={"to-menu-" <> @item.request_id} start role="menu">
          <.menu_group label="Send to">
            <.menu_choice
              :for={{name, address} <- handoff_choices(@item, @base)}
              on={name == handoff_to(@item)}
              phx-click={JS.push("readdress", value: %{"id" => @item.request_id, "to" => address})}
              popovertarget={"to-menu-" <> @item.request_id}
              popovertargetaction="hide"
            >
              {name}
            </.menu_choice>
          </.menu_group>
        </.panel_popover>
      </div>
      <%!-- Every word of it, as it will be read; a long one scrolls in its
      own box so the answer stays in reach. --%>
      <blockquote class={[
        "markdown-body mt-mid max-h-80 min-w-0 overflow-y-auto break-words rounded-lg px-mid py-near text-body",
        inset_class()
      ]}>
        {Loopyard.Markdown.to_html(@item.input["message"] || "", @there)}
      </blockquote>
      <div :if={@item.status == :open} class="flex flex-wrap items-center gap-mid pt-mid">
        <.button
          kind={:ask}
          phx-click="answer"
          phx-value-id={@item.request_id}
          phx-value-answer="allow"
        >Send to {handoff_to(@item)}</.button>
        <.button phx-click="answer" phx-value-id={@item.request_id} phx-value-answer="deny">
          Don't send
        </.button>
      </div>
      <.note :if={@item.status != :open} small quiet class="pt-near">
        {handoff_closed(@item.status)}
      </.note>
    </div>
    """
  end

  def item(%{item: %{kind: :permission}} = assigns) do
    assigns =
      assign(assigns,
        keep:
          assigns.item.status == :open &&
            Loopyard.AgentSettings.suggest(assigns.item.tool, assigns.item.input)
      )

    ~H"""
    <div class={
      if(@item.status == :open, do: ask_class(), else: ["rounded-xl p-mid", surface_class()])
    }>
      <p class="text-body">
        <span class="font-semibold">{@item[:harness] || "The agent"} wants to use {@item.tool}</span><span :if={
          @item.description
        }>: {@item.description}</span>
      </p>
      <p :if={is_binary(@item[:reason])} class={["pt-minor text-meta", quiet_class()]} data-reason>
        {@item.reason}
      </p>
      <%!-- Whole while it waits: what is allowed is read first, and a box
      that scrolls does not say there is more in it. --%>
      <.code
        kind={:output}
        max={if @item.status != :open, do: :short}
        class="mt-near"
        text={tool_input(@item)}
      />
      <%!-- One answer to a row, each with what it means under it: side by
      side they are a jumble to tell apart. Deny is last, furthest from Allow. --%>
      <div :if={@item.status == :open} class="space-y-near pt-mid" data-answers>
        <.answer
          kind={:ask}
          phx-click="answer"
          phx-value-id={@item.request_id}
          phx-value-answer="allow"
        >
          Allow
        </.answer>
        <.answer :if={@keep} phx-click="always_allow" phx-value-id={@item.request_id}>
          Always allow
          <:means>
            <span data-keep>
              Never ask for <span class="literal">{Loopyard.AgentSettings.describe(@keep)}</span>
              on any machine
            </span>
          </:means>
        </.answer>
        <.answer
          :if={@item.tool != "ExitPlanMode"}
          phx-click="allow_never_ask"
          phx-value-id={@item.request_id}
        >
          Allow, never ask again
          <:means>This agent stops asking, whatever it runs</:means>
        </.answer>
        <.answer phx-click="answer" phx-value-id={@item.request_id} phx-value-answer="deny">
          Deny
        </.answer>
      </div>
      <.note :if={@item.status != :open} small quiet class="pt-near">
        {if @item[:by] == :settings,
          do: "Refused by the settings for coding agents.",
          else: closed(@item.status)}
      </.note>
    </div>
    """
  end

  # Refused at a plan's limit: the agent waits for it to reset and goes on
  # by itself. While it waits, a card: which limit, the time left, a bar
  # filling from when it was hit to when it resets (the server's clock, told
  # each minute), and what else there is. Once over, a quiet line.
  def item(%{item: %{kind: :wait, status: :waiting}} = assigns) do
    assigns = assign(assigns, wait_card(assigns.item))

    ~H"""
    <div class="rounded-xl bg-brand-amber/10 p-mid dark:bg-brand-amber-bright/10" data-wait>
      <p class={["placard", tone_class(:warn)]}>{@title}</p>
      <p class="pt-minor text-title tabular-nums">{@headline}</p>
      <.gauge :if={@done} used={@done} tone={:warn} label="Time to the reset" class="mt-near" />
      <p class={["pt-near text-meta", quiet_class()]}>{@detail}</p>
      <div :if={!@watching} class="flex flex-wrap items-center gap-near pt-mid">
        <%!-- Never moved by itself: another account is the person's to pick. --%>
        <.link navigate={@base <> "/account"} data-shell="sheet" class={button_class()}>
          Use another account
        </.link>
        <.button phx-click="dont_wait">Don't wait</.button>
      </div>
    </div>
    """
  end

  def item(%{item: %{kind: :wait}} = assigns) do
    ~H"""
    <p class={["text-meta", quiet_class()]} data-wait>{wait_text(@item)}</p>
    """
  end

  # An attached picture is a picture, not a card with a file's name.
  def item(%{item: %{kind: :note, attachment: _, images: [_ | _]}} = assigns) do
    ~H"""
    <.images id={dom_id(@item) <> "-pictures"} images={@item.images} base={@base} shell={@pictures} />
    """
  end

  def item(%{item: %{kind: :note, attachment: file}} = assigns) do
    href = "#{assigns.base}/artifacts/#{file.sha}?name=#{URI.encode_www_form(file.name)}"
    preview = file.type == "application/pdf"
    assigns = assign(assigns, file: file, href: href, preview: preview)

    ~H"""
    <div
      data-delivery={if @preview, do: "preview", else: "download"}
      class="flex w-full max-w-sm items-center gap-near"
    >
      <div class="min-w-0 flex-1">
        <.file_chip
          name={@file.name}
          href={@href}
          delivery={if @preview, do: :preview, else: :download}
        />
      </div>
      <.icon_link
        :if={@preview}
        href={@href}
        download={@file.name}
        icon={:share}
        label={"Save or share #{@file.name}"}
      />
    </div>
    """
  end

  # Moved to another account: the wait card's own frame, settled (moss, not
  # amber), with the move drawn as one account to the other, so the card a
  # limit raised and the card that answered it read as one story.
  def item(%{item: %{kind: :note, from: _, to: to}} = assigns) when is_binary(to) do
    assigns =
      assign(assigns,
        was: account_of(assigns.accounts, assigns.item.from),
        now: account_of(assigns.accounts, to)
      )

    ~H"""
    <div class="rounded-xl bg-brand-moss/10 p-mid dark:bg-brand-moss-bright/10" data-moved>
      <p class={["placard", tone_class(:good)]}>Moved to another account</p>
      <p
        class="flex flex-wrap items-center gap-x-near gap-y-minor pt-minor text-title font-semibold"
        aria-label={"Moved from #{@was.name} to #{@now.name}."}
      >
        <span class={["flex min-w-0 items-center gap-near", quiet_class()]}>
          <LoopyardWeb.UI.Home.provider_mark icon={@was.icon} />
          <span class="truncate">{@was.name}</span>
        </span>
        <LoopyardWeb.UI.Display.line_icon
          name={:arrow_right}
          class={["size-5", tone_class(:good)]}
          weight="2.2"
        />
        <span class="flex min-w-0 items-center gap-near">
          <LoopyardWeb.UI.Home.provider_mark icon={@now.icon} />
          <span class="truncate font-semibold">{@now.name}</span>
        </span>
      </p>
      <p :if={@item.detail} class={["break-words pt-near text-meta", quiet_class()]}>
        {@item.detail}
      </p>
    </div>
    """
  end

  def item(%{item: %{kind: :note}} = assigns) do
    ~H"""
    <div class={["text-meta", note_tone(@item.tone)]}>
      <p>{note_text(@item, @accounts)}</p>
      <%!-- Its own line breaks are kept, so none of the markup's may be in it. --%>
      <p
        :if={@item.detail}
        class="whitespace-pre-wrap break-words pt-minor opacity-80"
        phx-no-format
      >{@item.detail}</p>
    </div>
    """
  end

  # A decision the person made on something Claude asked: what, and who
  # decided. Orange, the colour it was asked in, now settled. One nobody
  # answered in time is the same line gone grey: over, and not an error.
  def item(%{item: %{kind: :decision}} = assigns) do
    ~H"""
    <div
      class="flex items-start gap-mid text-body"
      data-decision={if @item.expired, do: "expired", else: "answered"}
    >
      <%!-- A filled disc with the answer drawn out of it: a check, or the
      plus turned into a cross. Out of time, the disc is a clock's face. --%>
      <span
        class={[
          "mt-minor flex h-5 w-5 flex-none items-center justify-center rounded-full",
          if(@item.expired,
            do: "bg-neutral-500 text-white dark:bg-neutral-400 dark:text-brand-ink",
            else: "bg-brand-flame text-white dark:bg-brand-flame-bright dark:text-brand-ink"
          )
        ]}
        aria-hidden="true"
      >
        <LoopyardWeb.UI.Display.line_icon
          name={
            cond do
              @item.expired -> :hands
              @item.approved -> :check
              true -> :cross
            end
          }
          class="h-3 w-3"
          weight="3"
        />
      </span>
      <div class="min-w-0 flex-1">
        <p>
          <span class="font-medium">{@item.title}</span><span
            :for={{label, from, to} <- @item.rows}
            class={quiet_class()}
          > · {label} {from} → <span class="text-neutral-900 dark:text-neutral-100">{to}</span></span>
        </p>
        <p class={["text-meta", quiet_class()]}>
          {cond do
            @item.expired -> "Expired unanswered. Nothing was approved."
            @item.auto -> "Made without asking"
            @item.approved -> "Approved" <> if(@item.by, do: " by #{author(@item.by)}", else: "")
            true -> "Declined" <> if(@item.by, do: " by #{author(@item.by)}", else: "")
          end}
        </p>
      </div>
    </div>
    """
  end

  def item(assigns), do: ~H""

  attr :id, :string, required: true
  attr :files, :list, required: true, doc: "`%{name:, sha:, type:, width:, height:}` each"
  attr :base, :string, required: true
  attr :pictures, :string, default: nil

  @doc """
  Files kept by hash for an agent, drawn as a message's are, but small:
  pictures as square thumbnails that open whole, anything else by name. For what is shown
  before it is sent, such as a message one agent proposes to another.
  """
  def attachments(assigns) do
    {images, files} =
      Enum.split_with(assigns.files, &Loopyard.Artifacts.image?(&1.type))

    assigns =
      assign(assigns,
        images:
          Enum.map(
            images,
            &%{sha: &1.sha, media_type: &1.type, width: &1[:width], height: &1[:height]}
          ),
        others: Enum.map(files, &%{name: &1.name, sha: &1.sha})
      )

    ~H"""
    <.images id={@id} images={@images} base={@base} shell={@pictures} thumbs />
    <.files files={@others} base={@base} preview={@pictures in ["preview", "preview-reply"]} />
    """
  end

  attr :files, :list, required: true
  attr :base, :string, required: true

  attr :preview, :boolean, required: true

  # Files sent with a message that are not pictures, by name. One kept as a
  # file (a PDF) opens; text went inside the message and is only named.
  defp files(assigns) do
    ~H"""
    <p :if={@files != []} class="flex flex-wrap gap-near pt-near">
      <.file_chip
        :for={file <- @files}
        name={file.name}
        href={file.sha && "#{@base}/artifacts/#{file.sha}"}
        delivery={if @preview && file.sha, do: :preview, else: :new_tab}
      />
    </p>
    """
  end

  attr :id, :string, required: true
  attr :images, :list, required: true
  attr :base, :string, required: true
  attr :shell, :string, default: "window"
  attr :thumbs, :boolean, default: false, doc: "squares even for one picture"

  # A picture is drawn from a copy the size the screen needs (`srcset`: the
  # browser asks, `ArtifactController` makes it once), never the original,
  # which only opening it shows: a phone decoding full-size screenshots by
  # the dozen drops frames.
  # Pictures stand as they are, with no frame: a screenshot brings its own
  # edge. One is shown whole, no taller than a few lines of the conversation.
  # Several are packed into a grid of equal squares, each cut to fill its
  # own, so five of them are still one message; each opens whole, at a page
  # of its own (`/pictures/:sha`). The app shows the file itself, in the
  # system's viewer, with the page's other pictures beside it (`preview`).
  # Each picture keeps its own id, so a row added beside it while the turn
  # goes on patches around it: without one, every new step took the picture
  # out and put a fresh one in, which loaded again (a flicker on a phone).
  defp images(assigns) do
    agent =
      case assigns.base do
        "/agents/" <> id -> if Loopyard.id?(id), do: id
        _ -> nil
      end

    images =
      assigns.images
      |> Enum.uniq_by(& &1.sha)
      |> Enum.map(fn image ->
        size =
          case image do
            %{width: w, height: h} when is_integer(w) and is_integer(h) -> {w, h}
            _ -> agent && Loopyard.Artifacts.dimensions(agent, image.sha)
          end

        Map.put(image, :size, size)
      end)

    assigns =
      assign(assigns, images: images, grid: assigns.thumbs or match?([_, _ | _], images))

    ~H"""
    <div
      :if={@images != []}
      id={@id}
      data-pictures={length(@images)}
      class={["mt-near", @grid && "grid max-w-md grid-cols-3 gap-minor sm:grid-cols-4"]}
    >
      <%!-- The app shows a picture itself: a picture alone is one to look
      at (Hyperkit), so it is not a link there, or opens it in a window
      (`window`). In a browser it is a link to the picture file: the
      browser shows an image as it shows any, and Back is back. No viewer
      of our own. --%>
      <.picture
        :for={image <- @images}
        :if={@shell in ["preview", "preview-reply"]}
        id={"#{@id}-#{image.sha}"}
        image={image}
        base={@base}
        grid={@grid}
        full
        actions={@shell == "preview-reply" && "#{@id}-#{image.sha}-reply"}
      />
      <%!-- On the agent's own page in a browser a picture opens whole over
      the conversation, at its own address (`look`): Reply is there, and
      Back is back. Nothing is drawn on the picture. --%>
      <.link
        :for={image <- @images}
        :if={@shell == "look"}
        id={"#{@id}-#{image.sha}"}
        patch={"#{@base}/pictures/#{image.sha}"}
        class={["focus-ring block rounded-lg", @grid && "aspect-square", !@grid && "w-fit max-w-full"]}
      >
        <.picture image={image} base={@base} grid={@grid} />
      </.link>
      <.link
        :for={image <- @images}
        :if={@shell == "window"}
        id={"#{@id}-#{image.sha}"}
        patch={"#{@base}/pictures/#{image.sha}"}
        data-shell={@shell}
        data-shell-share={"#{@base}/artifacts/#{image.sha}"}
        class={["focus-ring block rounded-lg", @grid && "aspect-square"]}
      >
        <.picture image={image} base={@base} grid={@grid} />
      </.link>
      <a
        :for={image <- @images}
        :if={is_nil(@shell)}
        id={"#{@id}-#{image.sha}"}
        href={"#{@base}/artifacts/#{image.sha}"}
        class={["focus-ring block rounded-lg", @grid && "aspect-square"]}
      >
        <.picture image={image} base={@base} grid={@grid} />
      </a>
    </div>
    <%!-- What the app's viewer can do with a picture while it is looked at
    (Hyperkit, `data-shell-actions`): Reply, which the viewer draws and
    presses here. Never seen in the page, and nothing is drawn on a picture.
    The press itself puts the caret in the message box, so a phone brings
    its keyboard up: a field focused later, when the server has answered,
    gets none there. --%>
    <div :if={@shell == "preview-reply" and @images != []} id={@id <> "-actions"} hidden>
      <.link
        :for={image <- @images}
        id={"#{@id}-#{image.sha}-reply"}
        patch={"#{@base}/pictures/#{image.sha}/reply"}
        phx-click={Phoenix.LiveView.JS.focus(to: "#composer textarea")}
        data-shell-icon="arrowshape.turn.up.left"
      >
        Reply
      </.link>
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :image, :map, required: true
  attr :base, :string, required: true
  attr :grid, :boolean, default: false
  attr :full, :boolean, default: false, doc: "the file itself is the largest size offered"
  attr :actions, :any, default: false, doc: "ids of what the app's viewer can do with it"

  defp picture(assigns) do
    url = "#{assigns.base}/artifacts/#{assigns.image.sha}"
    srcset = Loopyard.ImageDelivery.srcset(url, assigns.image.size, assigns.full)
    assigns = assign(assigns, url: url, srcset: srcset)

    ~H"""
    <img
      src={"#{@url}?w=#{if @grid, do: 480, else: 960}"}
      id={@id}
      data-shell-actions={@actions}
      srcset={@srcset}
      sizes={picture_sizes(@grid, @image.size)}
      alt="Image from the conversation"
      width={@image.size && elem(@image.size, 0)}
      height={@image.size && elem(@image.size, 1)}
      style={!@grid && room(@image.size)}
      loading="lazy"
      decoding="async"
      class={
        [
          # Held or tapped, it is the picture that answers, and words in it
          # are not picked up as text to select.
          "select-none rounded-lg ring-1 ring-black/10 dark:ring-white/10",
          cond do
            @grid and @full -> "block aspect-square h-auto w-full object-cover"
            @grid -> "h-full w-full object-cover"
            @image.size -> "h-auto max-w-full"
            true -> "max-h-80 w-auto max-w-full"
          end
        ]
      }
    />
    """
  end

  # Quick Look reads the largest srcset entry. Keep the inline slot within
  # 960 physical pixels on Retina displays, including a 3x phone. Match the
  # height limit in room/1 so tall screenshots can use a smaller copy.
  defp picture_sizes(true, _), do: "8rem"

  defp picture_sizes(false, size) do
    limit =
      case size do
        {w, h} -> ", calc(24rem * #{w} / #{h})"
        _ -> ""
      end

    "(min-resolution: 3dppx) min(100vw, 320px#{limit}), min(100vw, 36rem, 480px#{limit})"
  end

  # The room a lone picture takes before it has loaded, so the conversation
  # under it does not jump as it comes: its own shape, as wide as it is
  # drawn (the column, 36rem, or what keeps it 24rem tall), never wider
  # than the picture is.
  defp room({w, h}),
    do: "aspect-ratio: #{w} / #{h}; width: min(100%, 36rem, #{w}px, calc(24rem * #{w} / #{h}))"

  defp room(_size), do: nil

  # --- steps: one row shape for all of them ---
  #
  # A run of steps, a step still going, a sub-agent, a background command:
  # each is one row, its icon in one column on the text's own left edge, its
  # words after, anything at the far end last. No boxes. What is going on
  # says so by moving, from real things only: its icon breathes while it is
  # running (the state is real), and a task's time ticks.

  attr :icon, :atom, required: true
  attr :live, :boolean, default: false
  attr :tone, :atom, default: nil
  attr :to, :string, default: nil, doc: "its own page, opened in a window of its own"
  attr :id, :string, default: nil
  slot :inner_block, required: true
  slot :trail

  # With somewhere to go, a row is a way out to a window of its own, to watch
  # it work: the app opens a window on a Mac, a sheet on a phone or an iPad
  # (`data-shell="window"`); a browser a tab (`target`), as a web page opens
  # anything meant to stand beside it. The whole row is the link.
  defp step_row(assigns) do
    ~H"""
    <a
      :if={@to}
      id={@id}
      href={@to}
      target="_blank"
      data-shell="window"
      data-popout
      title="Open in a window of its own"
      class={[
        "focus-ring group -mx-near flex min-h-9 items-center gap-near rounded-lg px-near text-meta",
        hover_class()
      ]}
    >
      <.step_icon name={@icon} live={@live} tone={@tone} />
      {render_slot(@inner_block)}
      <span class="ml-auto flex flex-none items-center gap-near pl-near">
        {render_slot(@trail)}
        <.popout_sign />
      </span>
    </a>
    <div :if={!@to} id={@id} class="flex min-h-9 items-center gap-near text-meta">
      <.step_icon name={@icon} live={@live} tone={@tone} />
      {render_slot(@inner_block)}
      <span :if={@trail != []} class="ml-auto flex flex-none items-center gap-near pl-near">
        {render_slot(@trail)}
      </span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :task, :map, required: true
  attr :base, :string, required: true

  # A sub-agent or a command left running: what it is, and while it runs
  # how long it has been at it, ticking; then the way in. How it stands is
  # the agents' own mark at the end of the row (turning while it runs, then
  # a tick, a point or two bars), not a word: the word is its label.
  defp task_row(assigns) do
    {word, tone} = task_words(assigns.task)
    running = assigns.task[:status] in ["running", "pending"]
    assigns = assign(assigns, word: word, tone: tone, running: running)

    ~H"""
    <.step_row
      icon={if @task[:agent] == false, do: :terminal, else: :agent}
      to={"#{@base}/tasks/#{String.replace_prefix(@id, "t:", "")}"}
    >
      <span class="min-w-0 truncate">{@task[:summary] || @task[:description] || task_kind(@task)}</span>
      <span class={["flex-none max-md:hidden", quiet_class()]}>{task_kind(@task)}</span>
      <:trail>
        <span
          :if={@running and is_integer(@task[:at])}
          id={"elapsed-" <> @id}
          phx-hook="Elapsed"
          data-since={@task[:at]}
          class={["tabular-nums", quiet_class()]}
        ></span>
        <LoopyardWeb.UI.Rail.agent_mark tone={@tone} label={@word} />
      </:trail>
    </.step_row>
    """
  end

  defp stack_icon(:ok), do: :check
  defp stack_icon(:error), do: :cross
  defp stack_icon(_), do: :steps

  defp stack_tone(:error), do: :bad
  defp stack_tone(_), do: nil

  # What a step is, as an icon: from its tool's name.
  @doc "An item's plain text, as it would be pasted: what was said, or a command and what it gave back."
  def raw(%{kind: :tool} = item) do
    asked =
      case item.input do
        %{"command" => command} when is_binary(command) -> "$ " <> command
        %{} = input when map_size(input) > 0 -> Jason.encode!(input, pretty: true)
        _ -> Tools.name(item)
      end

    case Tools.printable(item.output) do
      {:text, text} -> asked <> "\n\n" <> text
      _ -> asked
    end
  end

  def raw(%{kind: :plan, steps: steps}),
    do:
      Enum.map_join(steps, "\n", fn {text, status} ->
        if(status == "completed", do: "[x] ", else: "[ ] ") <> text
      end)

  def raw(%{text: text}) when is_binary(text), do: text
  def raw(_item), do: ""

  # What a sub-agent did is as wide as everything else, and starts where
  # everything else does: a hairline in the margin beside it says whose it is.
  defp nested(%{parent: parent}) when is_binary(parent),
    do:
      "chat-nested relative before:absolute before:inset-y-0 before:right-full before:w-0.5 before:rounded-full before:bg-black/15 dark:before:bg-white/20"

  defp nested(_), do: nil

  defp tool_input(%{input: %{"command" => command}}) when is_binary(command), do: "$ " <> command

  defp tool_input(%{input: input}) do
    case Jason.encode(input, pretty: true) do
      {:ok, json} when byte_size(json) > 4_000 -> String.slice(json, 0, 4_000) <> "\n…"
      {:ok, json} -> json
      _ -> inspect(input)
    end
  end

  @doc "Whom a hand-off (SendMessage) goes to, as the person knows it."
  def handoff_to(%{to: to} = item) when is_binary(to),
    do: handoff_to(%{item | input: Map.put(item.input || %{}, "to", to)} |> Map.delete(:to))

  def handoff_to(%{messaging: module, input: %{"to" => to}})
      when not is_nil(module) and is_binary(to) and to != "" do
    # One of this Loopyard's agents is said by the name it has now; anything
    # else (a session Loopyard did not start) by what Claude addressed.
    with id when is_binary(id) <- module.addressed(to),
         %{archived: false, name: name} when is_binary(name) and name != "" <-
           Loopyard.Agents.get(id) do
      name
    else
      _ -> to
    end
  end

  # Old records predate provider tags and used the original addressing scheme.
  def handoff_to(%{input: %{"to" => _}} = item) when not is_map_key(item, :messaging),
    do:
      handoff_to(
        Map.put(
          item,
          :messaging,
          Loopyard.Inference.Messaging.legacy()
        )
      )

  def handoff_to(_item), do: "another agent"

  defp handoff_choices(item, base) do
    sender = base |> String.split("/") |> List.last() |> Loopyard.Agents.get()
    agents = if sender, do: Loopyard.Inference.Messaging.choices(item.messaging, sender), else: []
    agents = Enum.sort_by(agents, &String.downcase(elem(&1, 0)))
    current = handoff_to(item)

    if Enum.any?(agents, &(elem(&1, 0) == current)),
      do: agents,
      else: [{current, item[:to] || item.input["to"]} | agents]
  end

  defp handoff_closed(:allowed), do: "Sent."
  defp handoff_closed(:denied), do: "Not sent."
  defp handoff_closed(status), do: closed(status)

  defp closed(:answered), do: "Answered."
  defp closed(:allowed), do: "Allowed."
  defp closed(:denied), do: "Denied."
  defp closed(:replied), do: "Answered in a message."
  defp closed(_), do: "No longer waiting."

  defp note_tone(:error), do: tone_class(:bad)
  defp note_tone(:ok), do: tone_class(:good)
  defp note_tone(_), do: quiet_class()

  defp note_text(%{account: id}, accounts) when is_binary(id),
    do: "Started on #{name(accounts, id)}."

  defp note_text(%{refused: wanted, still: now, why: why}, _accounts),
    do:
      "Couldn't switch to #{model_name(wanted)}: #{why}. " <>
        "Still on #{model_name(now)}."

  defp note_text(%{text: text}, _accounts), do: text

  defp wait_card(item) do
    which = limit_words(%{text: item[:limit]})
    left = if item[:ends] && item[:now], do: max(div(item.ends - item.now, 60_000), 0)

    done =
      if item[:ends] && item[:now] && item.ends > item.since,
        do: min(max((item.now - item.since) / (item.ends - item.since), 0.0), 1.0)

    {title, headline, detail} =
      if item.try == 0 do
        {which, left && "Goes on in " <> wait_left(left),
         join(resets_words(item[:limit]), "Then it carries on by itself. Nothing to do.")}
      else
        {"Still at the " <> String.downcase(which), left && "Trying again in " <> wait_left(left),
         "It went on and was turned away again. It tries a few more times."}
      end

    %{title: title, headline: headline || "Waiting for the reset", done: done, detail: detail}
  end

  # "Resets Dec 19 at 6am." from Claude's words.
  defp resets_words(text) when is_binary(text) do
    case Regex.run(~r/resets ([^.]+)/, text) do
      [_, at] -> "Resets " <> String.trim(at) <> "."
      _ -> nil
    end
  end

  defp resets_words(_), do: nil

  defp join(nil, b), do: b
  defp join(a, b), do: a <> " " <> b

  defp wait_text(%{status: :resumed} = item),
    do: "#{limit_words(%{text: item[:limit]})} reset. It went on by itself."

  defp wait_text(%{status: :cancelled} = item),
    do:
      join(
        "#{limit_words(%{text: item[:limit]})}. Not waiting for it.",
        resets_words(item[:limit])
      )

  defp wait_text(item), do: "#{limit_words(%{text: item[:limit]})}. Went on before it reset."

  defp name(accounts, id),
    do: Enum.find_value(accounts, "an account that was removed", &(&1.id == id && &1.name))

  # An account as the move card draws it: its name and its provider's mark.
  defp account_of(accounts, id) do
    case Enum.find(accounts || [], &(&1.id == id)) do
      nil ->
        %{name: "An account that was removed", icon: nil}

      account ->
        %{name: account.name, icon: Loopyard.Inference.Providers.for_account(account)[:icon]}
    end
  end

  @doc """
  Who wrote a message or made a decision, by the person's id kept with it:
  the name they have now, so a rename reaches every message they wrote, and
  a name another person takes later never claims them.
  """
  def author(id) do
    case Loopyard.People.get(id) do
      %{name: name} -> name
      nil -> "Someone no longer here"
    end
  end

  attr :kind, :atom, default: :plain
  attr :rest, :global
  slot :inner_block, required: true
  slot :means, doc: "what choosing it does, when its name does not say"

  # An answer as a row of its own, the width of the card.
  defp answer(assigns) do
    ~H"""
    <.button
      kind={@kind}
      class="w-full !justify-start !whitespace-normal py-near text-left"
      {@rest}
    >
      <span class="min-w-0">
        <span class="block">{render_slot(@inner_block)}</span>
        <span :if={@means != []} class={["block text-meta", quiet_class()]}>
          {render_slot(@means)}
        </span>
      </span>
    </.button>
    """
  end
end
