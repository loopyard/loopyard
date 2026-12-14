defmodule LoopyardWeb.Chat.Book do
  @moduledoc """
  A tool use as a page of its own reads it: written out, like code in a
  programming book. What Claude said, then the command and what it printed,
  then what it said next. No card around it and nothing folded: a command
  is a block with its `$` and its output, a file written is its code in
  colour, a file changed is the change, in colour, the lines that went
  marked `-` and the lines that came `+`.

  Used where a step is opened on its own (a turn, a sub-agent, a command, one
  item): the conversation itself keeps each run of steps to one line
  (`LoopyardWeb.Chat`). A long block shows its first lines (code) or its last
  (what a command printed, whose end is what matters) and keeps the rest a
  press away, in the page, with no script.

  Nothing a tool printed is trusted: plain text is escaped, and code in
  colour comes escaped from `Loopyard.Code`.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look

  alias LoopyardWeb.Chat.Tools

  # How much of a long block shows before the rest is a press away; past
  # `@most` lines nothing more is drawn at all (the page is the DOM's).
  @code_lines 40
  @output_lines 40
  @most 2_000

  attr :item, :map, required: true

  @doc "A tool use, written out for reading."
  def tool(%{item: %{name: "Bash", input: %{"command" => command}}} = assigns)
      when is_binary(command) do
    out =
      case Tools.printable(assigns.item.output) do
        {:text, text} ->
          # Nothing printed draws nothing, not an empty line.
          text = plain(text)
          if String.trim(text) == "", do: nil, else: {:text, String.trim_trailing(text)}

        other ->
          other
      end

    assigns =
      assign(assigns,
        command: Loopyard.Code.lines(command, "bash"),
        background: assigns.item.input["run_in_background"] == true,
        out: out
      )

    ~H"""
    <div class={block_class()} data-book="terminal">
      <div class="break-words">
        <div :for={{line, i} <- Enum.with_index(@command)} class="whitespace-pre-wrap" phx-no-format><span :if={i == 0} class={["select-none", prompt_class(@item.status)]}>$ </span><span :if={i > 0} class="select-none">{"  "}</span>{line}</div>
      </div>
      <p :if={@background} class={["pt-minor", quiet_class()]}>
        # left running in the background
      </p>
      <.capped
        :if={match?({:text, _}, @out)}
        lines={@out |> elem(1) |> String.split("\n")}
        keep={:tail}
        class={["break-words pt-near", out_class(@item.status)]}
      />
      <p :if={match?({:binary, _}, @out)} class={["pt-near font-sans", quiet_class()]}>
        {Tools.binary_line(@out)}
      </p>
      <span :if={@item.status == :running} class="terminal-cursor" aria-hidden="true"></span>
    </div>
    """
  end

  def tool(
        %{item: %{name: "Write", input: %{"file_path" => path, "content" => content}}} = assigns
      )
      when is_binary(path) and is_binary(content) do
    assigns =
      assign(assigns,
        path: path,
        lines: Loopyard.Code.lines(content, path),
        count: content |> String.trim_trailing("\n") |> String.split("\n") |> length()
      )

    ~H"""
    <div>
      <.caption path={@path} note={"wrote " <> lines(@count)} status={@item.status} />
      <div class={[block_class(), "overflow-x-auto"]} data-book="code">
        <.capped lines={@lines} keep={:head} class="w-max min-w-full" wrap={false} />
      </div>
      <.failed item={@item} />
    </div>
    """
  end

  def tool(%{item: %{name: name, input: %{"file_path" => path} = input}} = assigns)
      when name in ["Edit", "MultiEdit"] and is_binary(path) do
    assigns =
      assign(assigns,
        path: path,
        changes: input |> edits(name) |> Enum.map(&change(&1, path))
      )

    ~H"""
    <div>
      <.caption
        path={@path}
        note={if length(@changes) == 1, do: "changed", else: "#{length(@changes)} changes"}
        status={@item.status}
      />
      <div class="space-y-near">
        <div
          :for={rows <- @changes}
          class={[block_class(:flush), "overflow-x-auto"]}
          data-book="diff"
        >
          <div class="w-max min-w-full">
            <div :for={{sign, line} <- rows} class={["flex px-mid", row_class(sign)]}>
              <span
                class={["w-4 flex-none select-none", sign_class(sign)]}
                aria-label={sign_label(sign)}
              >{sign}</span><code class="whitespace-pre">{line}</code>
            </div>
          </div>
        </div>
      </div>
      <.failed item={@item} />
    </div>
    """
  end

  def tool(%{item: %{name: "Read", input: %{"file_path" => path}}} = assigns)
      when is_binary(path) do
    text =
      case Tools.printable(assigns.item.output) do
        {:text, text} when assigns.item.images == [] -> read_text(text)
        _ -> nil
      end

    assigns =
      assign(assigns,
        path: path,
        range: Tools.range(assigns.item.input),
        lines: text && Loopyard.Code.lines(text, path)
      )

    ~H"""
    <div>
      <.caption path={@path} note={@range || "read"} status={@item.status} />
      <div
        :if={@lines && @item.status != :error}
        class={[block_class(), "overflow-x-auto"]}
        data-book="code"
      >
        <.capped lines={@lines} keep={:head} class="w-max min-w-full" wrap={false} />
      </div>
      <.failed item={@item} />
    </div>
    """
  end

  def tool(%{item: %{name: name, input: %{"pattern" => pattern}}} = assigns)
      when name in ["Grep", "Glob"] and is_binary(pattern) do
    assigns = assign(assigns, out: Tools.printable(assigns.item.output))

    ~H"""
    <div>
      <.caption
        status={@item.status}
        words={Tools.name(@item) <> " " <> Tools.gist(@item)}
      />
      <div :if={match?({:text, _}, @out)} class={block_class()} data-book="terminal">
        <.capped
          lines={@out |> elem(1) |> String.split("\n")}
          keep={:head}
          class={["break-words", out_class(@item.status)]}
        />
      </div>
    </div>
    """
  end

  # Anything else: what it was, on a line of its own, and what it was given
  # and gave back as the conversation shows it, unboxed.
  def tool(assigns) do
    ~H"""
    <div>
      <.caption
        note={Tools.server(@item)}
        status={@item.status}
        words={Enum.join(Enum.reject([Tools.name(@item), Tools.gist(@item)], &is_nil/1), " · ")}
      />
      <Tools.body item={@item} flush />
    </div>
    """
  end

  attr :lines, :list, required: true

  attr :keep, :atom,
    required: true,
    doc: "`:head` for code, read from the top; `:tail` for output"

  attr :class, :any, default: nil
  attr :wrap, :boolean, default: true, doc: "false for code, which scrolls sideways"

  # Lines, all of them when there are few, else the first (code) or the last
  # (output) with the rest a press away in the page (`details`, no script).
  # The press is the line that says how many more; once open it is gone and
  # the block is whole.
  defp capped(assigns) do
    keep = if assigns.keep == :head, do: @code_lines, else: @output_lines
    lines = Enum.take(assigns.lines, @most)
    over = length(assigns.lines) - length(lines)
    hidden = max(length(lines) - keep, 0)

    {shown, rest} =
      cond do
        hidden <= 8 -> {lines, []}
        assigns.keep == :head -> Enum.split(lines, keep)
        true -> lines |> Enum.split(hidden) |> then(fn {rest, shown} -> {shown, rest} end)
      end

    assigns =
      assign(assigns,
        shown: shown,
        rest: rest,
        over: over,
        line_class: if(assigns.wrap, do: "whitespace-pre-wrap", else: "whitespace-pre")
      )

    ~H"""
    <div class={@class}>
      <details :if={@rest != [] and @keep == :tail} class="group">
        <summary class={summary_class()}>Show {count(@rest)} earlier lines</summary>
        <div :for={line <- @rest} class={@line_class}>{line(line)}</div>
      </details>
      <div :for={line <- @shown} class={@line_class}>{line(line)}</div>
      <details :if={@rest != [] and @keep == :head} class="group">
        <summary class={summary_class()}>Show {count(@rest)} more lines</summary>
        <div :for={line <- @rest} class={@line_class}>{line(line)}</div>
      </details>
      <p :if={@over > 0} class={["font-sans", quiet_class()]}>
        and {count(@over)} more lines, not shown
      </p>
    </div>
    """
  end

  # A line as drawn: an empty one still holds its height.
  defp line({:safe, _} = safe), do: if(IO.iodata_length(elem(safe, 1)) == 0, do: "\n", else: safe)
  defp line(""), do: "\n"
  defp line(text), do: text

  attr :path, :any, default: nil, doc: "the file, when it is about one"
  attr :note, :any, default: nil
  attr :status, :atom, required: true
  attr :words, :string, default: nil, doc: "what to say when there is no file"

  # The line over a block: the file (its last parts, the whole on hover) and
  # what was done to it. A file still being written says so by its colour.
  defp caption(assigns) do
    ~H"""
    <p class={["flex min-w-0 items-baseline gap-near pb-near text-meta", quiet_class()]}>
      <span
        :if={@path}
        class={["literal min-w-0 truncate", @status == :running && tone_class(:live)]}
        title={@path}
      >{short(@path)}</span>
      <span :if={@words} class="literal min-w-0 truncate">{@words}</span>
      <span :if={@note} class="flex-none">{@note}</span>
    </p>
    """
  end

  attr :item, :map, required: true

  # What came back from a write or a change that did not take: said under it.
  defp failed(assigns) do
    assigns = assign(assigns, out: Tools.printable(assigns.item.output))

    ~H"""
    <p
      :if={@item.status == :error and match?({:text, _}, @out)}
      class={["literal whitespace-pre-wrap break-words pt-near text-meta", tone_class(:bad)]}
      phx-no-format
    >{elem(@out, 1)}</p>
    """
  end

  # --- a change, as lines ---

  # One edit as rows of `{sign, line}`: the lines both sides share as they
  # are, then what went (`-`) and what came (`+`), each side in colour as a
  # whole, so a line in the middle of a string is still read as one.
  defp change({old, new}, path) do
    sides = {Loopyard.Code.lines(old, path), Loopyard.Code.lines(new, path)}

    List.myers_difference(split(old), split(new))
    |> Enum.map_reduce(sides, fn
      {:eq, lines}, {olds, news} ->
        n = length(lines)
        {Enum.map(Enum.take(news, n), &{" ", &1}), {Enum.drop(olds, n), Enum.drop(news, n)}}

      {:del, lines}, {olds, news} ->
        n = length(lines)
        {Enum.map(Enum.take(olds, n), &{"-", &1}), {Enum.drop(olds, n), news}}

      {:ins, lines}, {olds, news} ->
        n = length(lines)
        {Enum.map(Enum.take(news, n), &{"+", &1}), {olds, Enum.drop(news, n)}}
    end)
    |> elem(0)
    |> Enum.concat()
  end

  defp split(""), do: []
  defp split(text), do: text |> String.trim_trailing("\n") |> String.split("\n")

  defp edits(input, "Edit"), do: pair(input)

  defp edits(%{"edits" => edits}, "MultiEdit") when is_list(edits),
    do: Enum.flat_map(edits, &pair/1)

  defp edits(_input, _name), do: []

  defp pair(%{"old_string" => old, "new_string" => new}) when is_binary(old) and is_binary(new),
    do: [{old, new}]

  defp pair(_), do: []

  # --- reading what came back ---

  # A file as Read gives it: each line numbered (`   12→`), with notes for
  # Claude after it. The code alone.
  defp read_text(text) do
    text
    |> String.replace(~r{<system-reminder>.*?</system-reminder>}s, "")
    |> String.trim_trailing()
    |> String.split("\n")
    |> Enum.map(&String.replace(&1, ~r/\A\s*\d+(→|\t)/u, "", global: false))
    |> Enum.join("\n")
  end

  # Colour and cursor codes mean nothing on a page.
  defp plain(text),
    do: text |> String.replace(~r/\e\[[0-9;?]*[A-Za-z]/, "") |> String.trim_trailing("\n")

  # --- words and classes ---

  defp short(path) do
    parts = Path.split(path)
    if length(parts) > 3, do: Path.join(["…" | Enum.take(parts, -3)]), else: path
  end

  defp lines(1), do: "1 line"
  defp lines(n), do: "#{n} lines"

  defp count(n) when is_integer(n) and n >= 1000,
    do:
      n
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
      |> String.reverse()

  defp count(n) when is_integer(n), do: Integer.to_string(n)
  defp count(list) when is_list(list), do: count(length(list))

  @doc "The calm surface every block of code or output stands on."
  def block_class(kind \\ :padded)
  def block_class(:padded), do: ["literal rounded-lg px-mid py-near text-meta", inset_class()]
  def block_class(:flush), do: ["literal rounded-lg py-near text-meta", inset_class()]

  defp summary_class,
    do: [
      "focus-ring cursor-pointer list-none py-minor font-sans group-open:hidden hover:underline",
      quiet_class()
    ]

  defp row_class("-"), do: "bg-brand-rose/10 dark:bg-brand-rose-bright/15"
  defp row_class("+"), do: "bg-brand-moss/10 dark:bg-brand-moss-bright/15"
  defp row_class(_), do: nil

  defp sign_class("-"), do: tone_class(:bad)
  defp sign_class("+"), do: tone_class(:good)
  defp sign_class(_), do: nil

  defp sign_label("-"), do: "removed"
  defp sign_label("+"), do: "added"
  defp sign_label(_), do: nil

  defp prompt_class(:running), do: tone_class(:live)
  defp prompt_class(:ok), do: tone_class(:good)
  defp prompt_class(:error), do: tone_class(:bad)
  defp prompt_class(_), do: quiet_class()

  defp out_class(:error), do: tone_class(:bad)
  defp out_class(_), do: soft_class()
end
