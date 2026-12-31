defmodule LoopyardWeb.UI do
  @moduledoc """
  Shared controls, fields and sections. UI.Frame owns page layouts,
  UI.Look supplies semantic styles, and UI.Display, UI.Listing, UI.Panel
  and UI.Rail compose controls into reusable content.

  The six type roles and five spacing steps live in assets/css/app.css
  and assets/tailwind.config.js. See docs/design-system.md.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Display, only: [line_icon: 1, account_use: 1]
  import LoopyardWeb.UI.Look

  attr :to, :string, default: nil, doc: "a page to go to (`navigate`)"
  attr :patch, :string, default: nil, doc: "the same page, another state of it"
  attr :href, :string, default: nil, doc: "outside the app's pages: a download, another site"
  attr :label, :string, required: true, doc: "what it does, for a reader who cannot see the sign"
  attr :icon, :atom, required: true, doc: "a `line_icon`"

  attr :small, :boolean,
    default: false,
    doc: "drawn small in a line of text; still 44px to a finger"

  attr :id, :string, default: nil

  attr :rest, :global,
    include: ~w(download target rel),
    doc: "a declaration for the native app, such as `data-shell`"

  @doc "A link that is a sign alone."
  def icon_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      patch={@patch}
      href={@href}
      title={@label}
      aria-label={@label}
      {@rest}
      class={
        if(@small,
          do: [
            "focus-ring tap-target inline-flex h-6 w-6 flex-none items-center justify-center rounded-md",
            hover_class(),
            quiet_class()
          ],
          else: icon_button_class()
        )
      }
    >
      <.line_icon
        name={@icon}
        class={if @small, do: "h-3.5 w-3.5", else: "h-6 w-6"}
        weight={if @small, do: "2.75", else: "1.7"}
      />
    </.link>
    """
  end

  attr :label, :string, required: true, doc: "what it does, for a reader who cannot see the sign"
  attr :icon, :atom, required: true, doc: "a `line_icon`"
  attr :type, :string, default: "button"
  attr :rest, :global, include: ~w(form name value disabled popovertarget popovertargetaction)

  @doc "A button that is a sign alone: as `icon_link` is, for something done here."
  def icon_button(assigns) do
    ~H"""
    <button type={@type} title={@label} aria-label={@label} class={icon_button_class()} {@rest}>
      <.line_icon name={@icon} class="h-6 w-6" weight="1.7" />
    </button>
    """
  end

  @doc """
  A sign alone, to tap: a fingertip's square, shaded only when pointed at.
  Every one (a link, a button, the gear) is this.
  """
  def icon_button_class,
    do: [
      "focus-ring inline-flex h-11 w-11 flex-none items-center justify-center rounded-lg",
      hover_class()
    ]

  attr :id, :string, required: true
  attr :host, :string, required: true, doc: "the host this page was reached at"
  attr :listen, :integer, required: true, doc: "the port, by Loopyard's number"
  attr :person, :string, required: true, doc: "whom its link is for: the reader's id"
  attr :tick, :integer, required: true, doc: "when its link was made; a new one makes a new link"
  attr :public_until, :integer, default: nil
  attr :small, :boolean, default: false, doc: "under a row, rather than on the port's own page"

  @doc """
  A port opened in a browser of the person's own (Safari, Firefox) without
  signing that browser in to Loopyard: a link the app hands to the system's
  browser, carrying a ticket good once for a few minutes
  (`Loopyard.Ports.Grants`), and a link to copy for any other browser.
  The copied link carries a ticket of its own: the plain address opens for
  nobody without one (a bare 404), so pasted into a browser it showed a
  blank page. Only while the port is open to anyone is the plain address
  copied, to hand to someone else. Says so when that browser will warn
  about the certificate, and when the port is open to anyone.
  """
  def browser_actions(assigns) do
    assigns =
      assign(
        assigns,
        browser_links(
          assigns.host,
          assigns.listen,
          assigns.person,
          assigns.tick,
          assigns.public_until
        )
      )

    ~H"""
    <div :if={@open} id={@id} class={["space-y-near", @small && "px-mid pb-near"]}>
      <div class="flex flex-wrap items-center gap-near">
        <a
          id={@id <> "-open"}
          href={@open}
          target="_blank"
          rel="noopener noreferrer"
          data-shell="external"
          class={[button_class(if(@small, do: :quiet, else: :plain)), "gap-near"]}
        >
          <.line_icon name={:browser} class="h-4 w-4" weight="2" /> Open in browser
        </a>
        <button
          :if={@copy}
          id={@id <> "-copy"}
          type="button"
          phx-hook="Copy"
          data-text={@copy}
          class={button_class(:quiet)}
        >
          Copy link
        </button>
      </div>
      <p :if={@copy && !@public_until} class={["text-meta", quiet_class()]}>
        A copied link opens it once, in any browser, for the next few minutes.
      </p>
      <p :if={@public_until} class={["text-meta", tone_class(:live)]}>
        Anyone with the link can open it, for {ends_in(@public_until)} more.
      </p>
      <p :if={@cert == :own_key} class={["text-meta", quiet_class()]}>
        Your browser will warn about this address: its certificate is this server's own, which
        browsers don't know. Web browsers in Remote access gives it one they trust.
      </p>
    </div>
    """
  end

  @doc """
  A port's links for a browser of the person's own: `open` (a ticket link
  to hand to the system's browser), `copy` (one of its own, or the plain
  address while it is open to anyone) and `cert` (`:own_key` when that
  browser will warn). Each ticket is good once, so the two differ.
  """
  def browser_links(host, listen, person, tick, public_until) do
    {shared, _} = Loopyard.Ports.shared(host, listen) || {nil, nil}
    {_, cert} = Loopyard.Ports.browser(host, listen) || {nil, nil}
    link = fn -> Loopyard.Ports.browser_link(host, listen, person, tick) end
    %{open: link.(), copy: if(public_until, do: shared, else: link.()), cert: cert}
  end

  @doc "How long a port open to anyone stays open: \"a day\", \"3 hours\"."
  def public_left(until), do: ends_in(until)

  # How long something that lasts a day has left: "a day" until it is
  # plainly less, then hours and minutes.
  defp ends_in(until) do
    case until - System.os_time(:second) do
      s when s > 23 * 3_600 -> "a day"
      s -> LoopyardWeb.UI.Words.lasting(s)
    end
  end

  attr :name, :string, required: true
  attr :href, :string, default: nil, doc: "where it opens, when it can be opened"

  attr :delivery, :atom, default: :new_tab, values: [:new_tab, :preview, :download]

  @doc "A file by its name: one attached to a message, sent or about to be."
  def file_chip(assigns) do
    ~H"""
    <.link
      :if={@href}
      href={@href}
      target={if @delivery == :new_tab, do: "_blank"}
      download={if @delivery == :download, do: @name}
      rel="noopener"
      title={@name}
      class={[
        "focus-ring",
        file_chip_class(),
        hover_class(),
        @delivery != :new_tab && "w-full py-near"
      ]}
    >
      <.file_chip_inner name={@name} delivery={@delivery} />
    </.link>
    <span :if={!@href} class={file_chip_class()}>
      <.file_chip_inner name={@name} />
    </span>
    """
  end

  defp file_chip_class,
    do: [
      "literal inline-flex min-h-8 max-w-full items-center gap-near rounded-md px-mid text-meta coarse:min-h-11",
      inset_class()
    ]

  attr :upload, :map, required: true
  attr :entry, :map, required: true
  attr :short, :boolean, default: false, doc: "under a small picture: the percent alone"

  @doc """
  How far a file on its way up has come. Drawn by the page itself
  (assets/js/uploads.js), byte by byte, also while the link is down.
  """
  def upload_progress(assigns) do
    ~H"""
    <div
      id={"up-#{@upload.ref}-#{@entry.ref}"}
      phx-update="ignore"
      data-up={"#{@upload.ref}:#{@entry.ref}"}
      hidden
      class="pt-minor"
    >
      <span class="block h-1 w-full overflow-hidden rounded-full bg-black/10 dark:bg-white/15">
        <span data-up-bar class="block h-full rounded-full bg-brand-iris" style="width: 0%"></span>
      </span>
      <p
        data-up-words={if @short, do: "short", else: "whole"}
        class={["pt-minor text-meta tabular-nums", quiet_class()]}
      >
      </p>
    </div>
    """
  end

  attr :class, :any, default: "h-4 w-4"

  @doc "The sign for a file that is not a picture."
  def file_icon(assigns) do
    ~H"""
    <svg
      class={["flex-none", @class]}
      viewBox="0 0 20 20"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M11.5 3H6a1 1 0 0 0-1 1v12a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1V6.5L11.5 3Z" /><path d="M11.5 3v3.5H15" />
    </svg>
    """
  end

  attr :name, :string, required: true

  attr :delivery, :atom, default: :new_tab

  defp file_chip_inner(assigns) do
    ~H"""
    <.file_icon class={if @delivery == :new_tab, do: "size-4", else: "size-6"} />
    <span class="min-w-0">
      <span class="block truncate">{@name}</span>
      <span :if={@delivery != :new_tab} class={["block font-sans text-meta", quiet_class()]}>
        <% ext = Path.extname(@name) |> String.trim_leading(".") %>
        <span :if={ext =~ ~r/^[a-zA-Z0-9]{1,6}$/} data-file-type class="uppercase">{ext} · </span>
        <span>{if @delivery == :preview, do: "Preview", else: "Download"}</span>
      </span>
    </span>
    """
  end

  attr :label, :string, required: true, doc: "what is being chosen"
  attr :event, :string, required: true
  attr :name, :string, required: true, doc: "the event's key for the choice"
  attr :value, :string, required: true, doc: "the choice in force"
  attr :options, :list, required: true, doc: "`{value, label}`, in order"
  attr :class, :any, default: nil

  @doc """
  A choice of a few as words on one line over a hairline, the one in force
  in full ink with the line under it drawn dark. No box and no track: it is
  a heading that can be pressed, on the column's own left edge. Both words
  are one weight, so choosing one moves nothing.
  """
  def segmented(assigns) do
    ~H"""
    <div
      role="group"
      aria-label={@label}
      class={["flex gap-major border-b border-black/10 dark:border-white/10", @class]}
    >
      <button
        :for={{value, label} <- @options}
        type="button"
        phx-click={@event}
        {%{"phx-value-#{@name}" => value}}
        aria-pressed={to_string(@value == value)}
        class={[
          "focus-ring -mb-px min-h-9 border-b-2 text-meta font-semibold coarse:min-h-11",
          if(@value == value,
            do: "border-neutral-900 dark:border-neutral-100",
            else: [
              "border-transparent",
              quiet_class(),
              "hover:text-neutral-900 dark:hover:text-neutral-100"
            ]
          )
        ]}
      >
        {label}
      </button>
    </div>
    """
  end

  attr :flash, :map, required: true

  @doc "What the last thing done came to, or why it did not, over the page."
  def flash_line(assigns) do
    ~H"""
    <p
      :if={msg = Phoenix.Flash.get(@flash, :error)}
      role="alert"
      class="mb-mid rounded-lg bg-rose-50 px-mid py-near text-body text-brand-rose dark:bg-rose-950/40 dark:text-brand-rose-bright"
    >
      {msg}
    </p>
    <p
      :if={msg = Phoenix.Flash.get(@flash, :info)}
      role="status"
      class="mb-mid rounded-lg bg-emerald-50 px-mid py-near text-body text-brand-moss dark:bg-emerald-950/40 dark:text-brand-moss-bright"
    >
      {msg}
    </p>
    """
  end

  attr :id, :string, default: nil

  attr :title, :string,
    default: nil,
    doc: "what this part is for, or nothing when what is in it says"

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  A part of a page set apart by a rule over it: something that stands on its
  own (turning a thing off, removing someone, a subscription), said in a
  heading and a sentence, with what can be done about it.
  """
  def ruled(assigns) do
    ~H"""
    <section
      id={@id}
      class={["border-t border-black/10 pt-major dark:border-white/10", @class]}
      {@rest}
    >
      <h2 :if={@title} class="text-body font-semibold">{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :label, :string, default: nil, doc: "none for a group that needs no name"
  attr :id, :string, default: nil
  attr :class, :any, default: nil, doc: "where it shows, when not everywhere"

  attr :gutter, :boolean,
    default: false,
    doc: "what is under the label is words and controls, on the words' edge"

  slot :inner_block, required: true

  @doc """
  A part of a page: its label and what is under it, set apart from the part
  before by the one spacing between parts. The first part under a title
  takes the title's spacing instead.
  """
  def section(assigns) do
    ~H"""
    <section id={@id} class={["pt-major first:pt-0", @class]}>
      <.group_label :if={@label} label={@label} />
      <div :if={@gutter} class="space-y-mid px-mid">{render_slot(@inner_block)}</div>
      <%= if !@gutter do %>
        {render_slot(@inner_block)}
      <% end %>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :flush, :boolean, default: false, doc: "over a box, whose edge it shares"

  @doc "The small heading over a group of rows, in the one label voice (`.placard`), on one line however long."
  def group_label(assigns) do
    ~H"""
    <%!-- A part's name as it is written, not in capitals: set apart by its
    weight and its quieter ink, the same in both columns and on every page. --%>
    <h2 class={["truncate pb-minor text-meta font-semibold", quiet_class(), !@flush && "px-mid"]}>
      {@label}
    </h2>
    """
  end

  # --- controls ---

  attr :kind, :atom,
    default: :plain,
    values: [:primary, :ask, :trouble, :plain, :quiet, :caution, :danger]

  attr :type, :string, default: "button"
  attr :class, :string, default: nil

  attr :small, :boolean,
    default: false,
    doc: "among a column's rows: their text's size, still a finger's height on a touch screen"

  attr :rest, :global,
    include:
      ~w(id disabled name value form data-earlier data-later data-url phx-hook phx-click phx-value-id phx-value-n phx-value-to phx-value-mode phx-value-answer phx-value-name data-confirm popovertarget popovertargetaction)

  slot :inner_block, required: true

  @doc "A button. Buttons in one row are the same size; fill carries the weight."
  def button(assigns) do
    ~H"""
    <button
      type={@type}
      class={[button_class(@kind), @small && small_button_class(), @class]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @doc """
  The classes of a button, for a link that is one too. A finger's height on a
  phone; on a screen with a pointer, the height of the text beside it.
  """
  def button_class(kind \\ :plain) do
    [
      "focus-ring inline-flex min-h-9 flex-none items-center justify-center whitespace-nowrap rounded-lg px-mid text-body disabled:opacity-50 coarse:min-h-11",
      kind == :primary &&
        "bg-brand-iris text-white font-medium hover:bg-brand-iris-deep dark:bg-brand-iris-deep dark:hover:bg-brand-iris",
      # The main way on in a part that has a colour of its own is in that
      # colour: orange where a person is asked, red where an error stopped it.
      kind == :ask &&
        "bg-brand-flame font-medium text-white hover:brightness-110 dark:bg-brand-flame-bright dark:text-brand-ink",
      kind == :trouble &&
        "bg-brand-rose/10 font-medium text-brand-rose hover:bg-brand-rose/20 dark:bg-brand-rose-bright/15 dark:text-brand-rose-bright dark:hover:bg-brand-rose-bright/25",
      kind == :plain &&
        [
          inset_class(),
          "font-medium hover:bg-black/10 dark:ring-1 dark:ring-inset dark:ring-white/10 dark:hover:bg-white/15"
        ],
      kind == :quiet && [soft_class(), hover_class()],
      # Undoing work: the amber of the striped part it takes away.
      kind == :caution &&
        "bg-brand-amber-bright font-medium text-brand-ink hover:brightness-95 dark:hover:brightness-110",
      kind == :danger &&
        "bg-brand-rose/10 text-brand-rose hover:bg-brand-rose/15 dark:text-brand-rose-bright"
    ]
  end

  @doc "A button set among a column's rows: their meta text, a little less room."
  # As tall as a row's text, not a finger: `tap-target` keeps the place to
  # press a finger's size around it.
  def small_button_class, do: "tap-target !min-h-8 !px-near !text-meta"

  slot :inner_block, required: true

  @doc "Buttons side by side, after what they act on."
  def actions(assigns) do
    ~H"""
    <div class="flex items-center gap-near">{render_slot(@inner_block)}</div>
    """
  end

  @doc """
  What floats over a page (a bar, the message box, the arrow back to the
  latest): the page's own colour, a little let through and blurred, so what
  passes under it is felt and not read.
  """
  def glass_class, do: "bg-brand-paper/85 backdrop-blur-md dark:bg-brand-ink/85"

  # The label of a control: the one label voice, over it.
  defp label_class, do: "placard block pb-minor"

  attr :n, :integer, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  @doc """
  One step of something made in steps: its number, what is being chosen, a
  line on why, and the way to choose. The number sits beside the step's name; on a
  wide screen the choices line up under the name, on a narrow one they take
  the whole width.
  """
  def step(assigns) do
    ~H"""
    <section class="grid grid-cols-[1.75rem_minmax(0,1fr)] gap-x-mid gap-y-near">
      <span
        class={[
          "flex h-7 w-7 items-center justify-center rounded-full text-meta font-semibold",
          inset_class()
        ]}
        aria-hidden="true"
      >
        {@n}
      </span>
      <h2 class="min-w-0 text-body font-semibold leading-7">{@label}</h2>
      <div class="col-span-2 min-w-0 md:col-span-1 md:col-start-2">
        <p :if={@hint} class={["pb-mid text-meta", quiet_class()]}>{@hint}</p>
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  attr :label, :string, required: true, doc: "said to a reader; the step above shows it"
  attr :name, :string, required: true
  attr :value, :any, default: nil

  attr :options, :list,
    required: true,
    doc:
      "maps: `value`, `title`, and maybe `line`, `note`; an account's `used` (and `word`) draws its week"

  @doc """
  One of a few, as cards: each says what it is, a line about it and a note,
  and the chosen one is ringed. For a choice worth reading before making.
  """
  def pick(assigns) do
    ~H"""
    <fieldset>
      <legend class="sr-only">{@label}</legend>
      <%!-- Columns that may shrink (`grid-cols-1`) and cards that may too
      (`min-w-0`): a long name ends in an ellipsis, it does not widen the page. --%>
      <div class="grid grid-cols-1 gap-near sm:grid-cols-2">
        <label
          :for={option <- @options}
          class={[
            "flex min-h-11 min-w-0 cursor-pointer flex-col justify-center gap-minor px-mid py-mid has-[:checked]:ring-2 has-[:checked]:ring-brand-iris has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-brand-iris dark:has-[:checked]:ring-brand-iris-bright",
            card_class()
          ]}
        >
          <input
            type="radio"
            name={@name}
            value={option.value}
            checked={to_string(option.value) == to_string(@value || "")}
            class="sr-only"
          />
          <.account_use
            :if={Map.has_key?(option, :used)}
            name={option.title}
            used={option.used}
            limits={option[:limits] || []}
            word={option[:word]}
            strong
            class="text-body"
          />
          <span :if={!Map.has_key?(option, :used)} class="flex items-baseline gap-near">
            <span class="min-w-0 flex-1 truncate text-body font-semibold">{option.title}</span>
            <span :if={option[:note]} class={["placard flex-none", tone_class(:live)]}>
              {option.note}
            </span>
          </span>
          <span :if={option[:line]} class={["break-words text-meta", quiet_class()]}>{option.line}</span>
        </label>
      </div>
    </fieldset>
    """
  end

  attr :label, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  @doc "A labelled form field; the control goes in the slot."
  def field(assigns) do
    ~H"""
    <label class="block">
      <span class={label_class()}>{@label}</span>
      {render_slot(@inner_block)}
      <span :if={@hint} class={["block pt-minor text-meta", quiet_class()]}>{@hint}</span>
    </label>
    """
  end

  attr :type, :string, default: "text"
  attr :name, :string, required: true
  attr :value, :any, default: nil

  attr :literal, :boolean,
    default: false,
    doc: "what goes in is machine text: a path, a code, a token"

  attr :class, :any, default: nil, doc: "where it sits: padding only"

  attr :rest, :global,
    include:
      ~w(placeholder autocomplete maxlength required readonly form phx-debounce aria-label autofocus pattern inputmode)

  @doc "A box to type in. Every one on every page is this."
  def input(assigns) do
    ~H"""
    <input
      type={@type}
      name={@name}
      value={@value}
      class={[input_class(), @literal && "literal", @class]}
      {@rest}
    />
    """
  end

  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, default: nil
  attr :options, :list, required: true, doc: "`{text, value}` or `{text, value, note}`"

  attr :quiet, :boolean,
    default: false,
    doc: "the label is already said above; keep it for a reader only"

  attr :compact, :boolean, default: false

  @doc """
  One of a few, all in view: a labelled box of rows, each with its radio
  button, what it is and a note at the end. No menu to open.
  """
  def choice(assigns) do
    ~H"""
    <fieldset>
      <legend class={[label_class(), @quiet && "sr-only"]}>
        {@label}
      </legend>
      <div class={[box_class(), @compact && "flex flex-wrap gap-minor p-minor"]}>
        <label
          :for={option <- @options}
          class={[
            "flex min-h-9 cursor-pointer items-center gap-mid py-minor coarse:min-h-11",
            if(@compact,
              do:
                "flex-auto justify-center rounded-lg px-near text-meta font-medium has-[:checked]:bg-brand-iris/15 has-[:checked]:text-brand-iris dark:has-[:checked]:text-brand-iris-bright focus-within:ring-2 focus-within:ring-inset focus-within:ring-brand-iris",
              else: "px-mid text-body has-[:checked]:bg-brand-iris/10"
            ),
            hover_class()
          ]}
        >
          <input
            type="radio"
            name={@name}
            value={elem(option, 1)}
            checked={to_string(elem(option, 1)) == to_string(@value || "")}
            class={if @compact, do: "sr-only", else: "h-4 w-4 flex-none accent-brand-iris"}
          />
          <span class={["min-w-0 truncate", !@compact && "flex-1"]}>{elem(option, 0)}</span>
          <span
            :if={tuple_size(option) == 3 and elem(option, 2)}
            class={["flex-none text-meta", quiet_class()]}
          >
            {elem(option, 2)}
          </span>
        </label>
      </div>
    </fieldset>
    """
  end

  @doc "The classes of a text input or select, so every one looks the same."
  def input_class,
    do: [
      "focus-ring block min-h-9 w-full rounded-lg border-0 px-mid text-body coarse:min-h-11",
      inset_class()
    ]

  attr :state, :map, required: true, doc: "`Loopyard.SignIn.state/0`"

  @doc """
  The steps of a Claude sign-in under way: open the address, come back with
  the code. The page it is on handles `sign_in_code` and `sign_in_cancel`.
  """
  def sign_in_steps(assigns) do
    ~H"""
    <div id="sign-in" class="space-y-mid">
      <div
        :if={@state.phase in [:installing, :starting, :exchanging]}
        class={["flex items-center gap-mid rounded-xl p-mid text-body", surface_class()]}
      >
        <span
          class="size-4 flex-none animate-spin rounded-full border-2 border-current border-t-transparent opacity-60"
          aria-hidden="true"
        ></span>
        {case @state.phase do
          :installing -> "Installing Claude Code…"
          :starting -> "Opening Claude sign-in…"
          :exchanging -> "Checking with Claude…"
        end}
      </div>

      <div :if={@state.phase == :awaiting_code} class="space-y-mid">
        <section class={["rounded-xl p-mid", surface_class()]}>
          <.sign_in_step n="1" title="Sign in to Claude">
            Sign in on Claude's page with the account to add.
          </.sign_in_step>
          <a
            href={@state.url}
            target="_blank"
            rel="noopener"
            data-shell="external"
            class={[button_class(:plain), "mt-mid w-full"]}
          >
            Open Claude sign-in ↗
          </a>
        </section>

        <section class={["rounded-xl p-mid", surface_class()]}>
          <.sign_in_step n="2" title="Paste the code">
            When you are signed in, Claude shows a code. Copy it and paste it here.
          </.sign_in_step>
          <form id="sign-in-code" phx-submit="sign_in_code" class="mt-mid space-y-near">
            <.input
              name="code"
              literal
              class="h-12 w-full"
              aria-label="The code from Claude"
              placeholder="Paste the code"
              autocomplete="off"
              autocapitalize="off"
              spellcheck="false"
            />
            <.button type="submit" kind={:primary} class="w-full">Finish</.button>
          </form>
        </section>
      </div>

      <div
        :if={@state.phase == :failed}
        role="alert"
        class="rounded-xl bg-brand-rose/10 p-mid text-body text-brand-rose dark:text-brand-rose-bright"
      >
        {@state.error}
      </div>

      <div
        :if={@state.phase in [:installing, :starting, :awaiting_code, :exchanging]}
        class="text-center"
      >
        <.button kind={:quiet} phx-click="sign_in_cancel">Cancel</.button>
      </div>
    </div>
    """
  end

  attr :n, :string, required: true
  attr :title, :string, required: true
  slot :inner_block

  defp sign_in_step(assigns) do
    ~H"""
    <div class="flex gap-mid">
      <span class="flex size-7 flex-none items-center justify-center rounded-full bg-brand-iris text-meta font-semibold text-white">
        {@n}
      </span>
      <div class="min-w-0">
        <p class="text-body font-semibold">{@title}</p>
        <p class={["text-meta", quiet_class()]}>{render_slot(@inner_block)}</p>
      </div>
    </div>
    """
  end

  attr :row, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :editing, :any, default: nil
  attr :at, :string, default: "page"
  attr :navigate, :string, default: nil, doc: "changed on a page of its own, which this opens"
  attr :window, :string, default: nil, doc: "a page this opens in a window of its own"
  attr :click, :string, default: nil, doc: "an event this sends when pressed, done at once"
  attr :click_at, :string, default: nil, doc: "sent with `click` as `at`"
  slot :inner_block

  @doc """
  One thing that is set: what it is called on the left, what it is now on the
  right. Pressing it (`edit`, with the row) opens the way to change it, in
  place; one changed elsewhere opens that page instead.
  """
  def setting(%{navigate: to} = assigns) when is_binary(to) do
    ~H"""
    <.link navigate={@navigate} id={"setting-#{@row}-#{@at}"} class={setting_class()}>
      <span class={["flex-none", quiet_class()]}>{@label}</span>
      <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
      <span aria-hidden="true" class={["w-3 flex-none text-center", faint_class()]}>›</span>
    </.link>
    """
  end

  # A window of its own in the app (`data-shell="window"`), a tab in a
  # browser: the same sign as every other way out to one (`popout_sign`).
  def setting(%{window: to} = assigns) when is_binary(to) do
    ~H"""
    <a
      href={@window}
      target="_blank"
      rel="noopener"
      data-shell="window"
      id={"setting-#{@row}-#{@at}"}
      class={["group", setting_class()]}
    >
      <span class={["flex-none", quiet_class()]}>{@label}</span>
      <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
      <.popout_sign />
    </a>
    """
  end

  # Something this page does at once when pressed (`click`, with `at`):
  # nothing to change in place, no page to go to.
  def setting(%{click: event} = assigns) when is_binary(event) do
    ~H"""
    <button
      type="button"
      phx-click={@click}
      phx-value-at={@click_at}
      id={"setting-#{@row}-#{@at}"}
      class={setting_class()}
    >
      <span class={["flex-none", quiet_class()]}>{@label}</span>
      <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
      <span aria-hidden="true" class={["w-3 flex-none text-center", faint_class()]}>›</span>
    </button>
    """
  end

  def setting(assigns) do
    ~H"""
    <div>
      <button
        type="button"
        phx-click="edit"
        phx-value-row={@row}
        aria-expanded={to_string(@editing == @row)}
        id={"setting-#{@row}-#{@at}"}
        class={setting_class()}
      >
        <span class={["flex-none", quiet_class()]}>{@label}</span>
        <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
        <span aria-hidden="true" class={["w-3 flex-none text-center", faint_class()]}>
          {if @editing == @row, do: "⌄", else: "›"}
        </span>
      </button>
      <div :if={@editing == @row} class="px-mid pb-mid pt-minor">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  defp setting_class,
    do: [
      "focus-ring flex min-h-11 w-full items-center gap-mid px-mid py-minor text-left text-body",
      hover_class()
    ]

  @doc """
  The sign for opening a window. Transcript links (`data-popout`) reveal
  it on hover or keyboard focus when the pointer can hover.
  """
  def popout_sign(assigns) do
    ~H"""
    <.line_icon
      name={:window}
      class={[
        "popout-sign h-4 w-4 transition-colors group-hover:text-brand-iris group-focus-visible:text-brand-iris dark:group-hover:text-brand-iris-bright dark:group-focus-visible:text-brand-iris-bright",
        faint_class()
      ]}
      weight="2"
    />
    """
  end

  attr :to, :string, required: true

  attr :what, :string,
    required: true,
    doc: "said to a reader: `Open this <what> in a window of its own`"

  attr :class, :any, default: nil

  @doc """
  A link to one thing in a conversation, at its own address, opened in a
  window of its own as every step's row is (`popout_sign`): the app's
  window, a browser's tab. Not on a phone, where the row has no room for it.
  """
  def permalink(assigns) do
    ~H"""
    <a
      href={@to}
      target="_blank"
      data-shell="window"
      data-popout
      aria-label={"Open this " <> @what <> " in a window of its own"}
      title={"Open this " <> @what <> " in a window of its own"}
      class={[
        "focus-ring tap-target group hidden w-8 flex-none items-center justify-center md:inline-flex",
        @class
      ]}
    >
      <.popout_sign />
    </a>
    """
  end
end
