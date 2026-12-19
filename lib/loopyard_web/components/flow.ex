defmodule LoopyardWeb.Flow do
  @moduledoc """
  The parts every way of getting in is built from, so they look and read
  the same wherever they are met: the page a device that is not signed in
  sees, numbered steps, a link as a code to scan with the ways to send it
  beside it, and something that went wrong with its way out.

  The words these pages share, kept to here:

  - Loopyard runs on one computer, which has a name. It is called by that
    name, or "your Loopyard"; never "the server", and never "this machine",
    because the page is as often read on a phone.
  - What signs in to it is a **device**: a phone, a tablet or a computer.
  - A device gets in by being **allowed** on a device that is signed in.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [button_class: 1]
  import LoopyardWeb.UI.Display, only: [line_icon: 1]

  import LoopyardWeb.UI.Look,
    only: [quiet_class: 0, faint_class: 0, lamp_class: 1, inset_class: 0, text_link: 1]

  @doc "What this Loopyard is called: the name its owner gave the computer it runs on."
  def name, do: Loopyard.Machines.local().name

  attr :wide, :boolean, default: false, doc: "room for a list of steps beside the page"
  attr :id, :string, default: nil
  slot :inner_block, required: true

  @doc """
  The page a device that is not signed in is shown: the name over one
  column, in the middle of the screen. On a wide screen it is drawn larger,
  so it is a page there and not a phone's column lost in the middle.
  """
  def page(assigns) do
    ~H"""
    <main id={@id} class="flex min-h-dvh items-center justify-center">
      <div class={column_class(@wide)}>
        <Brand.logo
          mark_class="h-8 w-8 flex-none"
          wordmark_class="text-title font-semibold tracking-tight"
        />
        {render_slot(@inner_block)}
      </div>
    </main>
    """
  end

  @doc "The column `page/1` is set in, for a page that draws its own."
  def column_class(wide \\ false) do
    [
      "w-full px-major py-apart md:[zoom:1.15] xl:[zoom:1.3] min-[2000px]:[zoom:1.6]",
      if(wide, do: "max-w-sm md:max-w-4xl", else: "max-w-sm")
    ]
  end

  attr :title, :string, required: true
  attr :id, :string, default: nil
  slot :inner_block, doc: "what it means, in a sentence or two"

  @doc "What a page of getting in is about: its one heading and the words under it."
  def head(assigns) do
    ~H"""
    <h1 id={@id} class="pt-major text-title font-semibold">{@title}</h1>
    <div :if={@inner_block != []} class="space-y-mid pt-mid text-body">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc "Steps, in order."
  def steps(assigns) do
    ~H"""
    <ol id={@id} class="space-y-major" {@rest}>{render_slot(@inner_block)}</ol>
    """
  end

  attr :n, :integer, required: true

  attr :now, :integer,
    default: nil,
    doc: "the step happening now, when the page knows: earlier ones are ticked, later ones wait"

  attr :title, :string, required: true
  attr :id, :string, default: nil
  slot :inner_block

  @doc """
  One step: its number, what to do, and whatever doing it needs. Given
  `now`, it is drawn done, happening or still to come. A step that is done
  folds to its name, so the one happening now is never below the screen.
  """
  def step(assigns) do
    assigns =
      assign(assigns,
        state:
          cond do
            assigns.now == nil -> :plain
            assigns.n < assigns.now -> :done
            assigns.n == assigns.now -> :now
            true -> :later
          end
      )

    ~H"""
    <li
      id={@id}
      class="grid grid-cols-[2rem_minmax(0,1fr)] gap-x-mid"
      aria-current={@state == :now && "step"}
    >
      <span class={[
        "flex h-8 w-8 items-center justify-center rounded-full text-body font-semibold",
        @state == :done && [lamp_class(:good), "text-white"],
        @state == :now && "bg-neutral-900 text-white dark:bg-white dark:text-neutral-900",
        @state == :plain && "ring-1 ring-black/20 dark:ring-white/25",
        @state == :later && ["ring-1 ring-black/15 dark:ring-white/20", faint_class()]
      ]}>
        <svg
          :if={@state == :done}
          class="h-4 w-4"
          viewBox="0 0 20 20"
          fill="currentColor"
          role="img"
          aria-label="done"
        >
          <path
            fill-rule="evenodd"
            clip-rule="evenodd"
            d="M16.7 5.3a1 1 0 0 1 0 1.4l-7.5 7.5a1 1 0 0 1-1.4 0L3.3 9.7a1 1 0 1 1 1.4-1.4l3.8 3.8 6.8-6.8a1 1 0 0 1 1.4 0Z"
          />
        </svg>
        <span :if={@state != :done}>{@n}</span>
      </span>
      <div class={["min-w-0 pt-minor", @state == :later && faint_class()]}>
        <h2 class="text-lead font-semibold">{@title}</h2>
        <div
          :if={@inner_block != [] and @state != :done}
          class={["pt-minor text-body", @state != :later && quiet_class()]}
        >
          {render_slot(@inner_block)}
        </div>
      </div>
    </li>
    """
  end

  attr :link, :string, default: nil, doc: "what the code says; none draws its empty place"

  attr :label, :string,
    required: true,
    doc: "what scanning it does, for a reader who cannot see it"

  attr :id, :string, default: nil
  attr :spent, :boolean, default: false, doc: "it no longer works: faded"
  attr :class, :any, default: "w-44"

  @doc "A link as a code for a camera: always on white, whatever the theme."
  def qr(assigns) do
    ~H"""
    <div
      id={@id}
      data-link={@link}
      class={[
        "aspect-square flex-none rounded-2xl bg-white p-mid shadow-sm ring-1 ring-black/5 dark:ring-white/10 [&>svg]:h-full [&>svg]:w-full",
        @spent && "opacity-25",
        @class
      ]}
      role="img"
      aria-label={@label}
    >
      {if @link, do: Phoenix.HTML.raw(Loopyard.Connect.svg(@link))}
    </div>
    """
  end

  attr :link, :string, default: nil
  attr :label, :string, required: true, doc: "the code's, for a reader who cannot see it"
  attr :id, :string, required: true
  attr :spent, :boolean, default: false

  attr :open, :string,
    default: nil,
    doc: "what the button that opens the link here says; none, no button"

  attr :share, :boolean,
    default: false,
    doc:
      "offer the system's share sheet (AirDrop, Messages) for the link: in the app, which has one"

  slot :inner_block, required: true, doc: "one line: what to do with the code and the link"

  @doc """
  A link for another device: its code, and under the code the link itself
  to copy or share. One line says what to do with them. Nothing here
  assumes what the other device is: a phone may be sent the link, and a
  computer may be shown the code.
  """
  def handoff(assigns) do
    ~H"""
    <div id={@id} class={["pt-mid", @spent && "pointer-events-none"]}>
      <.qr id={@id <> "-qr"} link={@link} label={@label} spent={@spent} />
      <div class={["flex flex-wrap gap-mid pt-mid", @spent && "opacity-25"]}>
        <button
          id={@id <> "-copy"}
          type="button"
          phx-hook="Copy"
          data-text={@link}
          disabled={@link == nil}
          class={button_class(:plain)}
        >
          Copy the link
        </button>
        <button
          :if={@share}
          id={@id <> "-share"}
          type="button"
          phx-hook="ShareLink"
          data-text={@link}
          disabled={@link == nil}
          class={button_class(:plain)}
        >
          Share the link
        </button>
        <a :if={@open && @link} id={@id <> "-open"} href={@link} class={button_class(:plain)}>
          {@open}
        </a>
      </div>
      <p class={["pt-mid", @spent && "opacity-25"]}>{render_slot(@inner_block)}</p>
    </div>
    """
  end

  attr :host, :string, required: true, doc: "the address used, as typed: `10.0.1.7:4040`"
  attr :name, :string, default: nil, doc: "what it is called, once whoever reads it may know"
  attr :way, :atom, required: true, values: [:direct, :relay, :here]
  attr :key_tail, :string, default: nil, doc: "the end of the key that answered"
  attr :id, :string, default: nil

  attr :connection, :boolean,
    default: false,
    doc:
      "in the app, at an address it holds by key: pressing it opens the app's connection screen"

  attr :servers, :boolean,
    default: false,
    doc:
      "in an app that has the screen (`Shell.servers?/1`): the way to its other servers, under it"

  attr :class, :any, default: nil, doc: "where it sits: margin only"

  @doc """
  The Loopyard a device is connecting to, as a thing: the address it used,
  which way, and the end of the key that answered, the one fact that makes
  it this Loopyard and no other. Its name only where the reader may know it.

  It is the connection, so in the app it is also the way to everything the
  app knows of it: pressed, it opens the app's own connection screen (each
  address checked, the way chosen, what happened lately), and under it is
  the way to the other servers the app knows. Only the app knows those, so
  a browser is shown the card alone.
  """
  def server(assigns) do
    ~H"""
    <div id={@id} class={@class}>
      <a
        :if={@connection}
        id={@id && @id <> "-connection"}
        href="loopyard://route?show=connection"
        class={["focus-ring flex items-center gap-mid rounded-xl p-mid", inset_class()]}
      >
        <.server_face {assigns} />
        <span class="sr-only">Connection details</span>
        <span class={["ml-auto flex-none text-lead", faint_class()]} aria-hidden="true">›</span>
      </a>
      <div :if={!@connection} class={["flex items-center gap-mid rounded-xl p-mid", inset_class()]}>
        <.server_face {assigns} />
      </div>
      <a
        :if={@servers}
        id={@id && @id <> "-servers"}
        href="loopyard://route?show=servers"
        class={[
          "focus-ring flex min-h-11 items-center justify-end gap-minor text-meta font-medium",
          quiet_class()
        ]}
      >
        Other servers <span aria-hidden="true">›</span>
      </a>
    </div>
    """
  end

  # In the app's own hands (`connection`) it is said in words: the app
  # checked the key and keeps the addresses, and shows both on its
  # connection screen for whoever wants them. A browser is shown them here,
  # having nowhere else to look.
  defp server_face(assigns) do
    ~H"""
    <span class="flex h-10 w-10 flex-none items-center justify-center rounded-full bg-white/80 dark:bg-white/10">
      <.line_icon name={:laptop} class="h-5 w-5" />
    </span>
    <span :if={@connection} class="block min-w-0">
      <span class="block truncate text-lead font-semibold">{@name || "Your Loopyard"}</span>
      <span class={["block truncate text-meta", quiet_class()]}>{reached(@way)}</span>
    </span>
    <span :if={!@connection} class="block min-w-0">
      <span class="block truncate text-lead font-semibold">{@name || @host}</span>
      <span class={["block truncate text-meta", quiet_class()]}>
        {if @name, do: @host <> " · "}{way(@way)}{if @key_tail && @way != :here,
          do: " · key …" <> @key_tail}
      </span>
    </span>
    """
  end

  defp reached(:direct), do: "Reached directly"
  defp reached(:relay), do: "Reached through the relay"
  defp reached(:here), do: "On this device"

  defp way(:direct), do: "Direct, encrypted"
  defp way(:relay), do: "Through the relay, encrypted"
  defp way(:here), do: "On this computer"

  attr :tail, :string, required: true, doc: "the end of a key, as `Loopyard.Pin.tail/1` gives it"
  attr :id, :string, default: nil
  attr :class, :any, default: nil, doc: "where it sits: margin only"

  @doc """
  The end of a machine's key, as tiles in two fours, like a sign-in code:
  the same eight characters Terminal printed on that machine ("Its key
  ends"), compared a character at a time. Machine text, so in the literal
  face, where a 0 and an O, an l and an I, differ.
  """
  def key_tail(assigns) do
    assigns =
      assign(assigns, groups: assigns.tail |> String.graphemes() |> Enum.chunk_every(4))

    ~H"""
    <div
      id={@id}
      class={["flex items-center gap-mid", @class]}
      role="img"
      aria-label={"Key ending " <> Enum.join(Enum.concat(@groups), " ")}
    >
      <div :for={group <- @groups} class="flex gap-minor">
        <span
          :for={char <- group}
          class={[
            "literal flex h-11 w-7 items-center justify-center rounded-lg text-lead font-semibold",
            "text-neutral-900 dark:text-white",
            inset_class()
          ]}
        >
          {char}
        </span>
      </div>
    </div>
    """
  end

  attr :digits, :string, default: nil, doc: "six digits; none draws their empty places"
  attr :id, :string, default: nil
  attr :class, :any, default: nil, doc: "where it sits: margin only"

  @doc """
  A sign-in code, as six tiles in two threes. Drawn the same on the device
  asking and on the one allowing it, so the two are compared at a glance.
  """
  def code(assigns) do
    assigns =
      assign(assigns,
        groups:
          case assigns.digits do
            <<a::binary-size(3), b::binary-size(3)>> -> [String.graphemes(a), String.graphemes(b)]
            _ -> [[nil, nil, nil], [nil, nil, nil]]
          end
      )

    ~H"""
    <div
      id={@id}
      class={["flex items-center gap-mid", @class]}
      role="img"
      aria-label={if @digits, do: "Code " <> LoopyardWeb.Asking.spaced(@digits), else: "No code yet"}
    >
      <div :for={group <- @groups} class="flex gap-minor">
        <span
          :for={digit <- group}
          class={[
            "flex h-14 w-11 items-center justify-center rounded-xl text-hero font-semibold tabular-nums",
            inset_class(),
            if(digit, do: "text-neutral-900 dark:text-white", else: faint_class())
          ]}
        >
          {digit || "·"}
        </span>
      </div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :id, :string, default: nil
  attr :class, :any, default: nil, doc: "where it sits: margin only"
  slot :inner_block, required: true, doc: "what happened, then what to do about it"

  @doc """
  Something that stopped this from going on, set apart from the steps: what
  happened and the way out of it, which is the slot's to give.
  """
  def problem(assigns) do
    ~H"""
    <div id={@id} role="status" class={["rounded-xl p-mid", inset_class(), @class]}>
      <p class="text-body font-semibold">{@title}</p>
      <div class={["space-y-mid pt-minor text-body", quiet_class()]}>{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :id, :string, default: "made-unreachable"
  attr :name, :string, required: true

  attr :app, :boolean,
    default: false,
    doc: "it is the app that cannot reach it: remote access too"

  @doc "No other device can reach this Loopyard: why, and the ways to fix it."
  def unreachable(assigns) do
    ~H"""
    <.problem id={@id} title={"Other devices can't reach #{@name} yet"}>
      <p>
        Loopyard is listening only on the computer it runs on. To let devices on your network
        in, stop it there and start it again with:
      </p>
      <LoopyardWeb.UI.Display.code copy text="loopyard server start --lan" />
      <p :if={@app}>
        Or <.text_link navigate="/remote">turn on remote access</.text_link>, and the app
        reaches {@name} from any network with nothing else to set up.
      </p>
    </.problem>
    """
  end
end
