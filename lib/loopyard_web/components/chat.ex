defmodule LoopyardWeb.Chat do
  @moduledoc """
  How each item of a conversation is drawn (see `Loopyard.Transcript` for the
  kinds). Screenshots are never hidden inside a collapsed row: an image is
  shown where it happened, full width, and opens at full size on a tap.
  """
  use LoopyardWeb, :html

  alias LoopyardWeb.Chat.{Stack, Tools}

  attr :id, :string, required: true
  attr :items, :any, required: true, doc: "a LiveView stream of items"
  attr :base, :string, required: true, doc: "the address everything here hangs off"
  attr :watching, :boolean, default: false, doc: "show, with nothing to press"
  attr :accounts, :list, default: []
  attr :open, :boolean, default: false, doc: "show what each tool was given and gave back"
  attr :link, :boolean, default: false, doc: "each message and command links to itself"
  attr :there, :any, default: nil, doc: "where the agent's localhost is: see `Markdown.to_html/2`"

  attr :step, :string,
    default: nil,
    doc:
      "how the native app opens a step's page (`data-shell`): `sheet` from the agent, as its Running now does; nothing from inside a step, which is a sheet already and opens the next in its place"

  attr :pictures, :string,
    default: "window",
    doc:
      "how the native app opens a picture (`data-shell`): `preview` where it shows files itself (Quick Look), else a window on the picture's page"

  slot :inner_block, doc: "what to say while there is nothing"

  @doc "A run of items, newest last, kept up to date in place."
  def items(assigns) do
    ~H"""
    <div id={@id} phx-update="stream" class="space-y-4">
      <p
        id={@id <> "-empty"}
        class={["hidden text-body only:block", quiet_class()]}
      >
        {render_slot(@inner_block)}
      </p>
      <%!-- A message taken back before it was sent keeps its place, unseen. --%>
      <%!-- `data-kind` lets the stylesheet join a run of tool calls into one block. --%>
      <div
        :for={{dom_id, item} <- @items}
        id={dom_id}
        hidden={item[:gone]}
        data-kind={item.kind}
        data-rewind-start={item[:rewind_ask] && ""}
      >
        <.rewind_here :if={item[:rewind_ask]} item={item} />
        <.item
          item={item}
          base={@base}
          watching={@watching}
          accounts={@accounts}
          open={@open}
          there={@there}
          step={@step}
          pictures={@pictures}
          at={@link && "#{@base}/items/#{String.replace_prefix(dom_id, "i-", "")}"}
        />
      </div>
    </div>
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
      class="rewind-here pb-4"
      aria-label="Rewind"
      phx-window-keydown="rewind_cancel"
      phx-key="escape"
    >
      <p class={["text-body font-semibold", tone_class(:bad)]}>
        Rewind to before this message
      </p>
      <p class={["max-w-prose pt-1 text-body", quiet_class()]}>
        {rewind_count(@item.rewind_ask)} leave the conversation, and Claude carries on
        from here. Files it changed stay changed; it is told which with your next message.
      </p>
      <p :if={@item.rewind_ask.working} class={["max-w-prose pt-2 text-body", tone_class(:warn)]}>
        Claude is working: rewinding stops it first, wherever it is.
      </p>
      <p
        :if={big = rewind_big(@item.rewind_ask)}
        class={["max-w-prose pt-2 text-body", tone_class(:warn)]}
      >
        <span class="font-semibold">That is a lot to take back:</span>
        {big}
        <span :if={@item.rewind_ask.files != []}>
          Edited since: {rewind_files(@item.rewind_ask.files)}.
        </span>
        Claude would carry on from an older conversation against newer files.
      </p>
      <div class="flex gap-2 pt-3">
        <button
          type="button"
          phx-click="rewind"
          phx-value-n={@item.n}
          data-rewind-confirm={@item.n}
          class={button_class(:danger)}
        >
          {if @item.rewind_ask.working, do: "Stop and rewind", else: "Rewind"}
        </button>
        <button type="button" phx-click="rewind_cancel" class={button_class(:quiet)}>
          Cancel
        </button>
      </div>
    </section>
    """
  end

  defp rewind_count(%{yours: yours, theirs: theirs}) do
    mine = if yours <= 1, do: "This message", else: "This message and your #{yours - 1} after it"
    if theirs == 0, do: mine, else: mine <> ", and all Claude did since,"
  end

  # Past any of these, a rewind is big enough to say so: the conversation
  # left behind and the files on disk have drifted apart.
  @big_yours 5
  @big_steps 30
  @big_files 10
  @big_age_s 30 * 60

  # What makes this rewind a big one, said plainly; nil when it is not.
  defp rewind_big(scope) do
    age = scope[:since] && rewind_age(scope.since)

    if scope.yours >= @big_yours or scope.steps >= @big_steps or
         length(scope.files) >= @big_files or (age && age >= @big_age_s) do
      [
        "#{scope.yours} of your messages",
        scope.steps > 0 && "#{scope.steps} steps Claude took",
        scope.files != [] && "#{length(scope.files)} files it edited",
        age && age >= 60 && "#{rewind_span(age)} of work"
      ]
      |> Enum.filter(& &1)
      |> Enum.join(", ")
      |> Kernel.<>(".")
    end
  end

  defp rewind_age(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, t, _} -> DateTime.diff(DateTime.utc_now(), t)
      _ -> nil
    end
  end

  defp rewind_age(ms) when is_integer(ms), do: div(Loopyard.now() - ms, 1000)
  defp rewind_age(%DateTime{} = t), do: DateTime.diff(DateTime.utc_now(), t)
  defp rewind_age(_), do: nil

  defp rewind_span(s) when s < 3600, do: "#{div(s, 60)} minutes"
  defp rewind_span(s) when s < 7200, do: "over an hour"
  defp rewind_span(s) when s < 86_400, do: "#{div(s, 3600)} hours"
  defp rewind_span(s), do: "#{div(s, 86_400)} days"

  defp rewind_files(files) do
    names = files |> Enum.take(6) |> Enum.map(&Path.basename/1)
    more = length(files) - length(names)
    Enum.join(names, ", ") <> if(more > 0, do: " and #{more} more", else: "")
  end

  @doc "The id an item takes in the page."
  def dom_id(%{id: id}), do: "i-" <> String.replace(id, ~r/[^A-Za-z0-9_-]/, "-")

  attr :item, :map, required: true
  attr :base, :string, required: true
  attr :watching, :boolean, default: false
  attr :accounts, :list, default: []
  attr :open, :boolean, default: false
  attr :at, :any, default: nil, doc: "this item's own address, when it is to link to itself"
  attr :there, :any, default: nil, doc: "where the agent's localhost is: see `Markdown.to_html/2`"
  attr :step, :string, default: nil, doc: "how the native app opens a step's page"
  attr :pictures, :string, default: "window", doc: "how the native app opens a picture"
  attr :scope, :string, default: "c", doc: "where on the page it is drawn, for ids of its own"

  def item(%{item: %{kind: :user}} = assigns) do
    ~H"""
    <%!-- Off-white with a little of the brand's violet in it: a person's
    words are set apart, not shouted. --%>
    <div class="rounded-xl bg-brand-iris-wash/50 px-4 py-3 dark:bg-brand-iris-wash-faint-dark">
      <div :if={@at} class="float-right -mr-2 -mt-1 ml-2 flex">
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
          <svg
            class="h-3.5 w-3.5"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            stroke-width="2.25"
            stroke-linecap="round"
            stroke-linejoin="round"
            aria-hidden="true"
          >
            <path d="M9 14 4 9l5-5" />
            <path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11" />
          </svg>
        </button>
        <.permalink to={@at} what="message" class="h-8" />
      </div>
      <p :if={@item[:by]} class="placard pb-1">
        {@item.by}
      </p>
      <p :if={@item.text != ""} class="whitespace-pre-wrap break-words text-body">{@item.text}</p>
      <.images images={@item.images} base={@base} shell={@pictures} />
      <.files files={@item[:files] || []} base={@base} />
      <%!-- Not with Claude yet: it goes when the turn ends, unless taken back. --%>
      <div :if={@item[:waiting]} class="flex flex-wrap items-center gap-2 pt-2">
        <span class={["placard mr-auto", tone_class(:warn)]}>Waiting to send</span>
        <.button :if={@at} phx-click="send_now" phx-value-n={@item.n}>Send now</.button>
        <.button :if={@at} phx-click="unsend" phx-value-n={@item.n}>Remove</.button>
      </div>
    </div>
    """
  end

  def item(%{item: %{kind: :text}} = assigns) do
    ~H"""
    <div class={["markdown-body min-w-0 break-words", nested(@item)]}>
      {Loopyard.Markdown.to_html(@item.text, @there)}
    </div>
    """
  end

  def item(%{item: %{kind: :thinking}} = assigns) do
    ~H"""
    <details class={["text-meta", quiet_class(), nested(@item)]}>
      <summary class="focus-ring inline-flex min-h-11 cursor-pointer items-center">Thought</summary>
      <p class="whitespace-pre-wrap break-words pb-2">{@item.text}</p>
    </details>
    """
  end

  # A run of steps as one line (`Chat.Stack`): what was done, counted, and
  # what is running now. With an address it opens the turn the run is in,
  # where each step is. A picture a step made is still shown where it
  # happened, and a sub-agent or background command keeps its way in.
  def item(%{item: %{kind: :stack}} = assigns) do
    assigns =
      assign(assigns,
        to: assigns[:at] && "#{assigns.base}/turns/#{assigns.item.key}",
        running: Enum.filter(assigns.item.steps, &(&1.status == :running and &1.tool))
      )

    ~H"""
    <div>
      <.link
        :if={@to}
        patch={@to}
        data-shell="window"
        class={[
          "focus-ring -mx-2 flex min-h-11 items-center gap-2 rounded-lg px-2 text-meta",
          hover_class()
        ]}
      >
        <.stack_line item={@item} />
        <span aria-hidden="true" class={["flex-none", quiet_class()]}>›</span>
      </.link>
      <p :if={!@to} class="flex min-h-11 items-center gap-2 text-meta">
        <.stack_line item={@item} />
      </p>
      <p :for={step <- @running} class="flex min-h-8 items-center gap-2 text-meta">
        <span class="w-4 flex-none" />
        <span class="flex-none font-semibold">{step.name}</span>
        <span class={["min-w-0 flex-1 truncate", quiet_class(), step.literal && "literal"]}>
          {step.gist}
        </span>
      </p>
      <.link
        :for={step <- @item.steps}
        :if={step.task && step.task[:shown] != false}
        navigate={"#{@base}/tasks/#{String.replace_prefix(step.id, "t:", "")}"}
        data-shell={@step}
        class={[
          "focus-ring flex min-h-11 items-center gap-2 rounded-lg px-3 text-meta",
          hover_class()
        ]}
      >
        <span class={["min-w-0 flex-1 truncate", quiet_class()]}>{task_line(step.task)}</span>
        <span class="flex-none text-brand-iris dark:text-brand-iris-bright">Open ›</span>
      </.link>
      <%!-- What the steps made, together: one grid, not a picture a step. --%>
      <.images images={Enum.flat_map(@item.steps, & &1.images)} base={@base} shell={@pictures} />
    </div>
    """
  end

  # Every tool shares one frame: a line saying what it was, then what it was
  # given and gave back, drawn by that tool's renderer (`Chat.Tools`). The
  # frame is the one fill; nothing inside it is a box of its own.
  def item(%{item: %{kind: :tool}} = assigns) do
    ~H"""
    <div class={nested(@item)}>
      <details
        open={assigns[:open]}
        class={["group", card_class()]}
      >
        <summary class="focus-ring flex min-h-11 cursor-pointer list-none items-center gap-2 px-3 text-meta">
          <.tool_mark status={@item.status} />
          <span class="min-w-0 truncate font-semibold">{Tools.name(@item)}</span>
          <span :if={Tools.server(@item)} class={["min-w-0 truncate", quiet_class()]}>
            {Tools.server(@item)}
          </span>
          <span class={[
            "min-w-0 flex-1 truncate",
            quiet_class(),
            Tools.literal_gist?(@item) && "literal"
          ]}>
            {Tools.gist(@item)}
          </span>
          <.permalink :if={assigns[:at]} to={@at} what="command" class="-mr-2 min-h-11" />
        </summary>
        <Tools.body item={@item} />
      </details>
      <%!-- A sub-agent or a background command has a page of its own. --%>
      <.link
        :if={@item.task && @item.task[:shown] != false}
        navigate={"#{@base}/tasks/#{String.replace_prefix(@item.id, "t:", "")}"}
        data-shell={@step}
        class={[
          "focus-ring flex min-h-11 items-center gap-2 rounded-lg px-3 text-meta",
          hover_class()
        ]}
      >
        <span class={["min-w-0 flex-1 truncate", quiet_class()]}>
          {task_line(@item.task)}
        </span>
        <span class="flex-none text-brand-iris dark:text-brand-iris-bright">Open ›</span>
      </.link>
      <.images images={@item.images} base={@base} shell={@pictures} />
    </div>
    """
  end

  # Someone following along sees what is being asked, with nothing to press.
  def item(%{item: %{kind: kind, status: :open}, watching: true} = assigns)
      when kind in [:question, :permission] do
    ~H"""
    <div class={ask_class()}>
      <p class={["placard", tone_class(:ask)]}>Waiting for its owner</p>
      <p :for={question <- @item[:questions] || []} class="pt-1 text-body">{question["question"]}</p>
      <p :if={@item.kind == :permission} class="pt-1 text-body">
        Claude wants to use {@item.tool}<span :if={@item.description}>: {@item.description}</span>
      </p>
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
        class="mt-8 first-of-type:mt-0"
      >
        <input type="hidden" name={"text[#{index}]"} value={question["question"]} />
        <legend class="pb-2">
          <span
            :if={question["header"]}
            class={["placard block", tone_class(:ask)]}
          >{question["header"]}</span>
          <span class="block text-body font-semibold">{question["question"]}</span>
        </legend>
        <label
          :for={option <- List.wrap(question["options"])}
          class={[
            "flex min-h-11 cursor-pointer items-start gap-3 rounded-lg px-2 py-2",
            hover_class()
          ]}
        >
          <input
            type={if question["multiSelect"], do: "checkbox", else: "radio"}
            name={"choice[#{index}][]"}
            value={option["label"]}
            class="mt-1 h-dot w-dot flex-none accent-brand-iris"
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
          class={[input_class(), "mt-2"]}
          autocomplete="off"
        />
      </fieldset>
      <div class="pt-6"><.button type="submit" kind={:primary}>Send answer</.button></div>
    </form>
    """
  end

  def item(%{item: %{kind: :question}} = assigns) do
    ~H"""
    <div class={["rounded-xl px-4 py-3", surface_class()]}>
      <p :for={question <- @item.questions} class="text-body">
        <span class={quiet_class()}>{question["question"]}</span>
        <span>{@item.answers[question["question"]] || closed(@item.status)}</span>
      </p>
    </div>
    """
  end

  def item(%{item: %{kind: :permission}} = assigns) do
    ~H"""
    <div class={if(@item.status == :open, do: ask_class(), else: ["rounded-xl p-4", surface_class()])}>
      <p class="text-body">
        <span class="font-semibold">Claude wants to use {@item.tool}</span><span :if={
          @item.description
        }>: {@item.description}</span>
      </p>
      <.code kind={:output} max={:short} class="mt-2" text={tool_input(@item)} />
      <div :if={@item.status == :open} class="flex gap-3 pt-3">
        <.button
          kind={:primary}
          phx-click="answer"
          phx-value-id={@item.request_id}
          phx-value-answer="allow"
        >Allow</.button>
        <.button phx-click="answer" phx-value-id={@item.request_id} phx-value-answer="deny">Deny</.button>
      </div>
      <.note :if={@item.status != :open} small quiet class="pt-2">{closed(@item.status)}</.note>
    </div>
    """
  end

  def item(%{item: %{kind: :note}} = assigns) do
    ~H"""
    <div class={["text-meta", note_tone(@item.tone)]}>
      <p>{note_text(@item, @accounts)}</p>
      <p :if={@item.detail} class="whitespace-pre-wrap break-words pt-1 opacity-80">{@item.detail}</p>
    </div>
    """
  end

  def item(assigns), do: ~H""

  attr :files, :list, required: true
  attr :base, :string, required: true

  # Files sent with a message that are not pictures, by name. One kept as a
  # file (a PDF) opens; text went inside the message and is only named.
  defp files(assigns) do
    ~H"""
    <p :if={@files != []} class="flex flex-wrap gap-2 pt-2">
      <.file_chip
        :for={file <- @files}
        name={file.name}
        href={file.sha && "#{@base}/artifacts/#{file.sha}"}
      />
    </p>
    """
  end

  attr :images, :list, required: true
  attr :base, :string, required: true
  attr :shell, :string, default: "window"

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
  defp images(assigns) do
    assigns = assign(assigns, :grid, match?([_, _ | _], assigns.images))

    ~H"""
    <div
      :if={@images != []}
      data-pictures={length(@images)}
      class={["mt-2", @grid && "grid max-w-md grid-cols-3 gap-1 sm:grid-cols-4"]}
    >
      <.link
        :for={image <- @images}
        patch={"#{@base}/pictures/#{image.sha}"}
        data-shell={@shell}
        data-shell-share={"#{@base}/artifacts/#{image.sha}"}
        class={["focus-ring block rounded-lg", @grid && "aspect-square"]}
      >
        <img
          src={"#{@base}/artifacts/#{image.sha}?s=960"}
          srcset={Hyperkit.Images.srcset("#{@base}/artifacts/#{image.sha}")}
          sizes={if @grid, do: "8rem", else: "(max-width: 767px) 100vw, 28rem"}
          alt="Image from the conversation"
          loading="lazy"
          decoding="async"
          class={
            [
              # The picture is the link: held, it previews where it opens, and
              # words in it are not picked up as text to select.
              "select-none rounded-lg ring-1 ring-black/10 dark:ring-white/10",
              if(@grid, do: "h-full w-full object-cover", else: "max-h-80 w-auto max-w-full")
            ]
          }
        />
      </.link>
    </div>
    """
  end

  attr :item, :map, required: true

  defp stack_line(assigns) do
    ~H"""
    <.tool_mark status={Stack.status(@item)} />
    <span class={["min-w-0 truncate", quiet_class()]}>{Stack.summary(@item)}</span>
    """
  end

  attr :status, :atom, required: true

  defp tool_mark(%{status: :running} = assigns),
    do: ~H|<Brand.mark class={"h-4 w-4 flex-none " <> tone_class(:live)} animated />|

  defp tool_mark(%{status: :ok} = assigns),
    do: ~H|<span class={["flex-none", tone_class(:good)]} aria-label="Done">✓</span>|

  defp tool_mark(%{status: :error} = assigns),
    do: ~H|<span class={["flex-none", tone_class(:bad)]} aria-label="Failed">✕</span>|

  defp tool_mark(assigns),
    do: ~H|<span class={["flex-none", faint_class()]} aria-label="Interrupted">–</span>|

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

  def raw(%{text: text}) when is_binary(text), do: text
  def raw(_item), do: ""

  # What a sub-agent did sits under the call that started it, set in.
  defp nested(%{parent: parent}) when is_binary(parent), do: "pl-4 md:pl-6"

  defp nested(_), do: nil

  defp tool_input(%{input: %{"command" => command}}) when is_binary(command), do: "$ " <> command

  defp tool_input(%{input: input}) do
    case Jason.encode(input, pretty: true) do
      {:ok, json} when byte_size(json) > 4_000 -> String.slice(json, 0, 4_000) <> "\n…"
      {:ok, json} -> json
      _ -> inspect(input)
    end
  end

  # What a sub-agent or a background command is doing. Once it is over, what
  # Claude was told about it says everything.
  defp task_line(%{summary: summary}) when is_binary(summary), do: summary

  defp task_line(task),
    do: "#{task_kind(task)}: #{task[:description]} · #{task |> task_words() |> elem(0)}"

  defp closed(:answered), do: "Answered."
  defp closed(:allowed), do: "Allowed."
  defp closed(:denied), do: "Denied."
  defp closed(_), do: "No longer waiting."

  defp note_tone(:error), do: tone_class(:bad)
  defp note_tone(:ok), do: tone_class(:good)
  defp note_tone(_), do: quiet_class()

  defp note_text(%{account: id}, accounts) when is_binary(id),
    do: "Started on #{name(accounts, id)}."

  defp note_text(%{from: from, to: to}, accounts) when is_binary(to),
    do: "Moved from #{name(accounts, from)} to #{name(accounts, to)}."

  defp note_text(%{text: text}, _accounts), do: text

  defp name(accounts, id),
    do: Enum.find_value(accounts, "an account that was removed", &(&1.id == id && &1.name))
end
