defmodule LoopyardWeb.Chat.Book do
  @moduledoc """
  A tool use as a page of its own reads it: written out, like code in a
  programming book. What Claude said, then the command and what it printed,
  then what it said next. No card around it and nothing folded: a command
  is a block with its `$` and its output, a file written is its code in
  colour, a file changed is the change, in colour, the lines that went
  marked `-` and the lines that came `+`.

  This is the one way a step is drawn, wherever it is: in the conversation
  when every step is shown, and on a page of its own (a turn, a sub-agent, a
  command, one item). Each has a line saying what it was (`head`), then what
  it did. Summarised, the conversation keeps a run of steps to one line
  instead (`LoopyardWeb.Chat.Stack`). A long block shows its first lines (code) or its last
  (what a command printed, whose end is what matters) and keeps the rest a
  press away, in the page, with no script.

  Nothing a tool printed is trusted: plain text is escaped, and code in
  colour comes escaped from `Loopyard.Code`.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI, only: [permalink: 1]

  alias LoopyardWeb.Chat.Tools

  # How much of a long block shows before the rest is a press away; past
  # `@most` lines nothing more is drawn at all (the page is the DOM's).
  @code_lines 40
  @output_lines 40
  @most 2_000

  attr :item, :map, required: true

  attr :at, :string,
    default: nil,
    doc: "the step's own address: its line ends in the way out to it"

  attr :head, :boolean,
    default: true,
    doc: "false where the page has already said what it is (a command's own page)"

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
    <.head :if={@head} item={@item} at={@at} gist={@item.input["description"]} />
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
      <.head :if={@head} item={@item} at={@at} path={@path} note={"wrote " <> lines(@count)} />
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
      <.head
        :if={@head}
        item={@item}
        at={@at}
        path={@path}
        note={if length(@changes) == 1, do: "changed", else: "#{length(@changes)} changes"}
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
    out = if assigns.item.images == [], do: Tools.printable(assigns.item.output), else: :none

    text =
      case out do
        {:text, text} -> read_text(text)
        _ -> nil
      end

    assigns =
      assign(assigns,
        out: out,
        path: path,
        range: Tools.range(assigns.item.input),
        lines: text && Loopyard.Code.lines(text, path)
      )

    ~H"""
    <div>
      <.head :if={@head} item={@item} at={@at} path={@path} note={@range} />
      <div
        :if={@lines && @item.status != :error}
        class={[block_class(), "overflow-x-auto"]}
        data-book="code"
      >
        <.capped lines={@lines} keep={:head} class="w-max min-w-full" wrap={false} />
      </div>
      <%!-- A file that is not text (a picture read as bytes) is never printed. --%>
      <p :if={match?({:binary, _}, @out)} class={["text-meta", quiet_class()]}>
        {Tools.binary_line(@out)}
      </p>
      <.failed item={@item} />
    </div>
    """
  end

  def tool(%{item: %{name: name, input: %{"pattern" => pattern}}} = assigns)
      when name in ["Grep", "Glob"] and is_binary(pattern) do
    assigns = assign(assigns, out: Tools.printable(assigns.item.output))

    ~H"""
    <div>
      <.head :if={@head} item={@item} at={@at} gist={Tools.gist(@item)} literal />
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
      <.head
        :if={@head}
        item={@item}
        at={@at}
        gist={Tools.gist(@item)}
        literal={Tools.literal_gist?(@item)}
      />
      <Tools.body item={@item} />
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

  attr :item, :map, required: true
  attr :at, :string, default: nil
  attr :path, :any, default: nil, doc: "the file, when it is about one"
  attr :gist, :any, default: nil, doc: "what it was about, when not a file"
  attr :literal, :boolean, default: false, doc: "the gist is machine text"
  attr :note, :any, default: nil, doc: "what was done, said last"

  # The line over every step, the same for all of them: its kind's icon
  # (which breathes while it runs, and is red when it failed), its name,
  # what it was about, what was done, and where it has an address of its
  # own the way out to it.
  defp head(assigns) do
    ~H"""
    <div class="flex min-h-9 min-w-0 items-center gap-near text-meta" data-step-head>
      <.step_icon
        name={kind_icon(@item.name)}
        live={@item.status == :running}
        tone={@item.status == :error && :bad}
      />
      <span class="flex-none font-semibold">{Tools.name(@item)}</span>
      <span :if={Tools.server(@item)} class={["flex-none", quiet_class()]}>
        {Tools.server(@item)}
      </span>
      <span :if={@path} class={["literal min-w-0 truncate", quiet_class()]} title={@path}>
        {short(@path)}
      </span>
      <span :if={!@path and @gist} class={["min-w-0 truncate", quiet_class(), @literal && "literal"]}>
        {@gist}
      </span>
      <span :if={@note} class={["flex-none", quiet_class()]}>{@note}</span>
      <.permalink :if={@at} to={@at} what="step" class="-mr-near ml-auto min-h-9" />
    </div>
    """
  end

  attr :name, :atom, required: true
  attr :live, :boolean, default: false
  attr :tone, :any, default: nil

  @doc "A step's icon: it breathes while the step runs, and takes a tone when it ended badly."
  def step_icon(assigns) do
    ~H"""
    <span class={[
      "flex h-4 w-4 flex-none items-center justify-center",
      @live && ["step-live", tone_class(:live)],
      !@live && ((@tone && tone_class(@tone)) || faint_class())
    ]}>
      <LoopyardWeb.UI.Display.line_icon name={@name} class="h-4 w-4" weight="2" />
    </span>
    """
  end

  @doc "The icon for a kind of tool."
  def kind_icon(name) when name in ~w(Bash BashOutput KillShell KillBash), do: :terminal
  def kind_icon(name) when name in ~w(Task Agent), do: :agent

  def kind_icon(name) when name in ~w(Read Edit Write MultiEdit NotebookEdit NotebookRead),
    do: :file

  def kind_icon(name) when name in ~w(Grep Glob LS), do: :search
  def kind_icon(name) when name in ~w(WebFetch WebSearch), do: :globe
  def kind_icon(_), do: :steps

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
