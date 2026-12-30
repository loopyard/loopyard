defmodule LoopyardWeb.UI.Listing do
  @moduledoc """
  A set of like things to look down and compare: agents, machines, ports,
  devices, people. One way of drawing every such list, so each reads as the
  others do.

  No box around anything. A row is a thing: what it is at the start (a
  mark, its name, a line about it), then the same facts about each in the
  same order. On a wide screen the facts are columns across the whole
  width, each under its heading, so one fact is read down the page; on a
  phone the name is over its facts, each under its own small label. A
  hairline is between rows and nothing else. Rows stand a major space
  apart, and what is inside a row is a near or minor space apart, so each
  row reads as one thing and never as a line of a table. Colour is for the fact that is
  out of the ordinary, which is what a person is looking for.

  The list owns its column count and available width. All rows use the
  same tracks in app.css, including when the sidebar is open.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Graph, only: [fill: 1]

  attr :navigate, :string, required: true
  attr :block, :boolean, default: false, doc: "make the whole cell a link"
  attr :push, :boolean, default: true, doc: "false for a top-level destination"
  slot :inner_block, required: true

  @doc "An inline record name or a linked cell in a list."
  def listing_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      data-shell={@push && "push"}
      class={["focus-ring rounded hover:underline", @block && "block"]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :id, :string, default: nil
  attr :lead, :string, required: true, doc: "the heading over the names: what the things are"
  attr :cols, :list, required: true, doc: "the heading over each fact, in the rows' order"

  attr :ends, :list,
    default: [],
    doc: "the headings of facts set at the end of their column (figures to add up by eye)"

  attr :acts, :string,
    default: nil,
    doc: "how wide a column its rows' `act`s take at the end on a wide screen (\"14rem\")"

  attr :class, :any, default: nil
  slot :inner_block, required: true, doc: "`listing_row`s"

  @doc "The list: its headings on a wide screen, then its rows."
  def listing(assigns) do
    ~H"""
    <ul
      id={@id}
      class={["listing px-mid", @acts && "listing-acts", @class]}
      style={"--listing-cols: #{length(@cols)};" <> if(@acts, do: " --listing-acts: #{@acts}", else: "")}
    >
      <li
        class={["listing-head pb-near text-meta font-medium", quiet_class()]}
        aria-hidden="true"
      >
        <span>{@lead}</span>
        <span :for={col <- @cols} class={col in @ends && "text-right"}>{col}</span>
        <span :if={@acts}></span>
      </li>
      {render_slot(@inner_block)}
    </ul>
    """
  end

  attr :id, :string, default: nil

  attr :wrap, :boolean,
    default: false,
    doc: "its line about it may take two lines, where it says several facts"

  attr :big_mark, :boolean,
    default: false,
    doc: "a mark that is a picture of it (a machine's chip)"

  attr :rest, :global
  slot :mark, doc: "its sign: a state's mark, an icon"
  slot :title, required: true, doc: "its name, most often a link to it"
  slot :sub, doc: "a line about it, under the name"
  slot :aside, doc: "one more line under that, of its own: what a part of it is doing"

  slot :act,
    doc:
      "what can be done with it, in plain sight: buttons side by side, in a column of their own at the row's end, on a phone a line of their own under its facts"

  slot :cell, doc: "a fact about it: as many, in the same order, as the list has `cols`" do
    attr :label, :string, doc: "the fact's name, said over it on a phone"
    attr :blank, :boolean, doc: "nothing to say here: kept as a column, left out on a phone"
    attr :end, :boolean, doc: "set at the end of its column"
  end

  @doc "One thing in a `listing/1`."
  def listing_row(assigns) do
    ~H"""
    <li
      id={@id}
      class="listing-item relative grid grid-cols-2 gap-x-mid gap-y-near border-t border-black/5 py-major dark:border-white/10"
      {@rest}
    >
      <%!-- The mark stands as tall as the name and its line, centred beside
      them: one sign to skim down, not a small one pushing the name over. --%>
      <div class="listing-name col-span-full flex min-w-0 items-center gap-mid">
        <span
          :if={@mark != []}
          class={[
            "flex flex-none items-center justify-center",
            @big_mark && "size-14",
            !@big_mark && "size-10"
          ]}
        >
          {render_slot(@mark)}
        </span>
        <div class="min-w-0 flex-1">
          <div class="truncate text-body font-semibold">{render_slot(@title)}</div>
          <div
            :if={@sub != []}
            class={[if(@wrap, do: "line-clamp-2", else: "truncate"), "text-meta", quiet_class()]}
          >
            {render_slot(@sub)}
          </div>
          <div
            :if={@aside != []}
            class={[if(@wrap, do: "line-clamp-3", else: "truncate"), "text-meta", quiet_class()]}
          >
            {render_slot(@aside)}
          </div>
        </div>
      </div>
      <div
        :for={cell <- @cell}
        class={[
          "min-w-0 text-body",
          cell[:blank] && "listing-blank",
          cell[:end] && "listing-end"
        ]}
      >
        <span :if={cell[:label]} class={["listing-label block text-meta", quiet_class()]}>
          {cell.label}
        </span>
        {render_slot(cell)}
      </div>
      <div :if={@act != []} class="listing-act col-span-full flex items-center gap-near">
        {render_slot(@act)}
      </div>
    </li>
    """
  end

  attr :used, :any, required: true, doc: "how full, 0 to 1, or nil when not known"
  attr :tone, :atom, default: nil, doc: "only when exceptional: `:warn` or `:bad`"
  attr :label, :string, required: true, doc: "what it measures, for a reader"
  slot :inner_block, required: true, doc: "the reading in words"

  @doc "A fact that is a share of a whole: its words over a thin bar of it."
  def listing_meter(assigns) do
    ~H"""
    <span class={["block truncate tabular-nums", @tone && tone_class(@tone)]}>
      {render_slot(@inner_block)}
    </span>
    <.fill
      :if={@used}
      used={@used}
      tone={@tone}
      look={:vivid}
      label={@label}
      class="mt-minor w-full max-w-40"
    />
    """
  end

  slot :inner_block, required: true

  @doc "A second, quieter line in a fact."
  def listing_note(assigns) do
    ~H"""
    <span class={["block truncate text-meta", quiet_class()]}>{render_slot(@inner_block)}</span>
    """
  end
end
