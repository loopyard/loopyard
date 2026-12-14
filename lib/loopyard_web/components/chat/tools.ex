defmodule LoopyardWeb.Chat.Tools do
  @moduledoc """
  What a tool use shows when it is opened: one small renderer per tool,
  chosen by the tool's name, each drawing inside the frame `LoopyardWeb.Chat`
  gives every tool (its line, its mark, its link). A tool nobody wrote one
  for gets the plain one: what it was given as names and values, and what it
  gave back as text.

  Every renderer draws inside the same `panel`, so a tool card's padding and
  spacing are one decision. Words are sans; only machine text (a command, a
  path, code, what a command printed) is `.literal`. Nothing a tool printed is trusted: it is
  only ever interpolated, never marked safe, and output that is not text
  (an image read as bytes, a binary) is never printed.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look

  @clip 4_000
  @edits ~w(Edit MultiEdit Write NotebookEdit)

  # --- the line in the frame ---

  @doc "The name the frame shows: an MCP tool's own part, not its server's."
  def name(%{name: "mcp__" <> rest}), do: rest |> String.split("__") |> List.last()
  def name(%{name: name}), do: name

  @doc "The MCP server a tool belongs to, said quietly beside its name, or nil."
  def server(%{name: "mcp__" <> rest}) do
    case String.split(rest, "__") do
      [server, _ | _] -> server
      _ -> nil
    end
  end

  def server(_), do: nil

  @doc "What the tool was about, in one line."
  def gist(%{input: %{"description" => text}}) when is_binary(text), do: text
  def gist(%{input: %{"command" => text}}) when is_binary(text), do: text
  def gist(%{input: %{"file_path" => path}}) when is_binary(path), do: short(path, 2)
  def gist(%{input: %{"notebook_path" => path}}) when is_binary(path), do: short(path, 2)
  def gist(%{input: %{"pattern" => text}}) when is_binary(text), do: text
  def gist(%{input: %{"query" => text}}) when is_binary(text), do: text
  def gist(%{input: %{"url" => text}}) when is_binary(text), do: text
  def gist(%{input: %{"prompt" => text}}) when is_binary(text), do: text
  def gist(%{input: %{"what" => text}}) when is_binary(text), do: text

  def gist(%{input: %{"action" => action, "value" => value}})
      when is_binary(action) and is_binary(value),
      do: action <> " → " <> value

  def gist(_), do: nil

  @doc "Whether the line's gist is machine text: a command, a path or a pattern."
  def literal_gist?(%{input: %{"description" => text}}) when is_binary(text), do: false
  def literal_gist?(%{input: %{"command" => text}}) when is_binary(text), do: true
  def literal_gist?(%{input: %{"file_path" => text}}) when is_binary(text), do: true
  def literal_gist?(%{input: %{"notebook_path" => text}}) when is_binary(text), do: true
  def literal_gist?(%{input: %{"pattern" => text}}) when is_binary(text), do: true
  def literal_gist?(_), do: false

  # --- the body, by tool ---

  attr :item, :map, required: true
  attr :flush, :boolean, default: false, doc: "on the page's own edge, with no frame around it"

  @doc "What a tool was given and gave back, drawn for that tool."
  def body(%{item: %{name: "Bash", input: %{"command" => command}}} = assigns)
      when is_binary(command) do
    assigns =
      assign(assigns,
        command: clip(command),
        background: assigns.item.input["run_in_background"] == true,
        out: printable(assigns.item.output)
      )

    ~H"""
    <.panel class="terminal literal rounded-b-lg bg-black/[.05] pt-near dark:bg-black/40">
      <pre class="whitespace-pre-wrap break-words"><span class={prompt_class(@item.status)}>$ </span>{@command}</pre>
      <p :if={@background} class={quiet_class()}># left running in the background</p>
      <pre
        :if={match?({:text, _}, @out)}
        class={[
          "max-h-96 overflow-y-auto whitespace-pre-wrap break-words",
          terminal_out(@item.status)
        ]}
      >{elem(@out, 1)}</pre>
      <p :if={match?({:binary, _}, @out)} class={["font-sans", quiet_class()]}>
        {binary_line(@out)}
      </p>
      <span :if={@item.status == :running} class="terminal-cursor" aria-hidden="true"></span>
    </.panel>
    """
  end

  def body(%{item: %{name: "WebFetch", input: %{"url" => url}}} = assigns) when is_binary(url) do
    assigns =
      assign(assigns,
        url: url,
        prompt: string(assigns.item.input, "prompt"),
        out: assigns.item.output |> unwrap_fetched() |> printable()
      )

    ~H"""
    <.panel flush={@flush}>
      <.web_link url={@url} />
      <p :if={@prompt} class={["whitespace-pre-wrap break-words", soft_class()]}>{@prompt}</p>
      <.out value={@out} status={@item.status} words />
    </.panel>
    """
  end

  def body(%{item: %{name: "WebSearch", input: %{"query" => query}}} = assigns)
      when is_binary(query) do
    assigns =
      assign(assigns,
        query: query,
        domains: assigns.item.input["allowed_domains"],
        out: printable(assigns.item.output)
      )

    ~H"""
    <.panel flush={@flush}>
      <p class="break-words">
        {@query}<span
          :if={is_list(@domains) and @domains != []}
          class={quiet_class()}
        > · on {Enum.join(@domains, ", ")}</span>
      </p>
      <.out value={@out} status={@item.status} words />
    </.panel>
    """
  end

  def body(%{item: %{name: "Read", input: %{"file_path" => path}}} = assigns)
      when is_binary(path) do
    assigns =
      assign(assigns,
        path: path,
        range: range(assigns.item.input),
        out: if(assigns.item.images == [], do: printable(assigns.item.output), else: :none)
      )

    ~H"""
    <.panel flush={@flush}>
      <.path path={@path} note={@range} />
      <.out value={@out} status={@item.status} class="[tab-size:4]" />
    </.panel>
    """
  end

  def body(%{item: %{name: name, input: input}} = assigns) when name in @edits do
    assigns =
      assign(assigns,
        path: string(input, "file_path") || string(input, "notebook_path"),
        edits: edits(name, input),
        content: name == "Write" && string(input, "content"),
        out: if(assigns.item.status == :error, do: printable(assigns.item.output), else: :none)
      )

    ~H"""
    <.panel flush={@flush}>
      <.path :if={@path} path={@path} note={@content && lines(@content)} />
      <div :if={@edits != []} class="literal max-h-96 space-y-near overflow-y-auto">
        <div :for={{old, new} <- @edits}>
          <.diff_line :for={line <- diff_lines(old)} sign="-" line={line} />
          <.diff_line :for={line <- diff_lines(new)} sign="+" line={line} />
        </div>
      </div>
      <pre
        :if={@content}
        class="literal max-h-96 overflow-y-auto whitespace-pre-wrap break-words"
      >{clip(@content)}</pre>
      <.out value={@out} status={@item.status} />
    </.panel>
    """
  end

  def body(%{item: %{name: name, input: %{"pattern" => pattern}}} = assigns)
      when name in ["Grep", "Glob"] and is_binary(pattern) do
    input = assigns.item.input

    assigns =
      assign(assigns,
        pattern: pattern,
        where: string(input, "path"),
        glob: string(input, "glob") || string(input, "type"),
        out: printable(assigns.item.output)
      )

    ~H"""
    <.panel flush={@flush}>
      <p class="literal break-all">
        {@pattern}<span :if={@where} class={quiet_class()}> in {@where}</span><span
          :if={@glob}
          class={quiet_class()}
        > · {@glob}</span>
      </p>
      <.out value={@out} status={@item.status} />
    </.panel>
    """
  end

  def body(%{item: %{name: name, input: input}} = assigns)
      when name in ["Task", "Agent"] and is_map(input) do
    assigns =
      assign(assigns,
        type: string(input, "subagent_type"),
        prompt: string(input, "prompt"),
        out: printable(assigns.item.output)
      )

    ~H"""
    <.panel flush={@flush}>
      <p :if={@type} class="placard">{@type}</p>
      <p
        :if={@prompt}
        class={["max-h-48 overflow-y-auto whitespace-pre-wrap break-words", soft_class()]}
      >
        {clip(@prompt)}
      </p>
      <.out value={@out} status={@item.status} words />
    </.panel>
    """
  end

  def body(%{item: %{name: name, input: input}} = assigns)
      when name in ["TodoWrite", "update_plan", "UpdatePlan"] do
    case todos(input) do
      nil ->
        generic(assigns)

      todos ->
        assigns =
          assign(assigns,
            todos: todos,
            out:
              if(assigns.item.status == :error, do: printable(assigns.item.output), else: :none)
          )

        ~H"""
        <.panel flush={@flush}>
          <ul class="space-y-minor">
            <li :for={{text, state} <- @todos} class="flex min-w-0 items-baseline gap-near">
              <span class={["w-4 flex-none text-center", todo_tone(state)]} aria-label={state}>
                {todo_mark(state)}
              </span>
              <span class={[
                "min-w-0 flex-1 break-words",
                state == "completed" && quiet_class()
              ]}>
                {text}
              </span>
            </li>
          </ul>
          <.out value={@out} status={@item.status} />
        </.panel>
        """
    end
  end

  def body(assigns), do: generic(assigns)

  # Anything without a renderer of its own: what it was given as names and
  # values, then what it gave back as text.
  defp generic(assigns) do
    assigns =
      assign(assigns,
        pairs: pairs(assigns.item[:input], gist(assigns.item)),
        out: printable(assigns.item[:output])
      )

    ~H"""
    <.panel flush={@flush}>
      <dl :if={@pairs != []} class="grid grid-cols-pairs items-baseline gap-x-mid gap-y-minor">
        <%= for {key, value, literal} <- @pairs do %>
          <dt class={["break-words", quiet_class()]}>{key}</dt>
          <dd class={[
            "max-h-48 min-w-0 overflow-y-auto whitespace-pre-wrap break-words text-body",
            literal && "literal"
          ]}>
            {value}
          </dd>
        <% end %>
      </dl>
      <.out value={@out} status={@item.status} />
    </.panel>
    """
  end

  # --- shared pieces ---

  attr :sign, :string, required: true
  attr :line, :string, required: true

  # One line of an edit. Written on one line: inside `whitespace-pre-wrap`
  # the template's own line breaks and indents would be drawn.
  defp diff_line(assigns) do
    ~H"""
    <p class={[
      "flex gap-near px-near",
      if(@sign == "-",
        do: "bg-brand-rose/10 dark:bg-brand-rose-bright/15",
        else: "bg-brand-moss/10 dark:bg-brand-moss-bright/15"
      )
    ]}>
      <span
        class={["flex-none select-none", tone_class(if(@sign == "-", do: :bad, else: :good))]}
        aria-label={if(@sign == "-", do: "removed", else: "added")}
      >{@sign}</span><span class="min-w-0 whitespace-pre-wrap break-words">{@line}</span>
    </p>
    """
  end

  attr :class, :any, default: nil
  attr :flush, :boolean, default: false
  slot :inner_block, required: true

  # The inside of the frame, the same for every tool: on the frame's own fill,
  # never a box of its own, on the line's left edge. Flush, on a page that
  # reads it (`Chat.Book`), with no frame: on the page's own edge.
  defp panel(assigns) do
    ~H"""
    <div class={["min-w-0 space-y-near text-meta", !@flush && "px-mid pb-mid", @class]}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :value, :any, required: true, doc: "from `printable/1`"
  attr :status, :atom, required: true
  attr :words, :boolean, default: false, doc: "prose, not code"
  attr :class, :any, default: nil

  # What the tool gave back: text in the one surface, height-capped, or a
  # quiet line where it was not text.
  defp out(%{value: {:text, text}} = assigns) do
    assigns = assign(assigns, text: text)

    ~H"""
    <pre class={[
      "max-h-96 overflow-y-auto whitespace-pre-wrap break-words",
      !@words && "literal",
      @status == :error && tone_class(:bad),
      @class
    ]}>{@text}</pre>
    """
  end

  defp out(%{value: {:binary, _}} = assigns) do
    ~H"""
    <p class={quiet_class()}>{binary_line(@value)}</p>
    """
  end

  defp out(assigns), do: ~H""

  attr :path, :string, required: true
  attr :note, :any, default: nil

  defp path(assigns) do
    ~H"""
    <p class="break-all" title={@path}>
      <span class="literal">{short(@path, 3)}</span><span :if={@note} class={quiet_class()}> · {@note}</span>
    </p>
    """
  end

  attr :url, :string, required: true

  # A link only for http and https; anything else stays words.
  defp web_link(assigns) do
    assigns = assign(assigns, parts: url_parts(assigns.url))

    ~H"""
    <a
      :if={@parts}
      href={@url}
      target="_blank"
      rel="noopener noreferrer"
      data-shell="external"
      title={@url}
      class="focus-ring literal block break-all text-brand-iris dark:text-brand-iris-bright"
    ><span class="font-semibold">{elem(@parts, 0)}</span><span class="opacity-70">{elem(@parts, 1)}</span></a>
    <p :if={!@parts} class="literal break-all">{@url}</p>
    """
  end

  # --- what came back ---

  @magic ["\x89PNG", "�PNG", "GIF8", <<0xFF, 0xD8, 0xFF>>, "%PDF", "PK\x03\x04", "\x7FELF"]

  @doc """
  Output as something safe to show: `{:text, text}`, `{:binary, bytes}` when
  it is not text, or `:none` when there is nothing. Not text is: invalid
  UTF-8, a known file signature at the start (after a Read's line number), or
  more than a twentieth of its first characters replacement or control
  characters.
  """
  def printable(nil), do: :none
  def printable(""), do: :none

  def printable(output) when is_binary(output) do
    if binary?(output), do: {:binary, byte_size(output)}, else: {:text, output}
  end

  def printable(_), do: :none

  defp binary?(output) do
    if String.valid?(output) do
      head = String.replace(output, ~r/\A\s*\d+(\t|→)/u, "", global: false)

      Enum.any?(@magic, &String.starts_with?(head, &1)) or
        strange_share(String.slice(output, 0, 2_000)) > 0.05
    else
      true
    end
  end

  defp strange_share(sample) do
    chars = String.to_charlist(sample)
    total = length(chars)

    strange =
      Enum.count(chars, fn c ->
        c == 0xFFFD or c == 0x7F or (c < 32 and c not in [?\t, ?\n, ?\r])
      end)

    if total == 0, do: 0, else: strange / total
  end

  @doc "What is said in place of output that is not text."
  def binary_line({:binary, bytes}), do: "Binary, not shown (#{size(bytes)} came back)"

  defp size(bytes) when bytes >= 1_048_576, do: "#{Float.round(bytes / 1_048_576, 1)} MB"
  defp size(bytes) when bytes >= 1024, do: "#{div(bytes, 1024)} KB"
  defp size(bytes), do: "#{bytes} bytes"

  # WebFetch may hand back its page wrapped in a tag of its own; the tag is
  # not what was fetched.
  defp unwrap_fetched(text) when is_binary(text),
    do: String.replace(text, ~r{^[ \t]*</?fetched-web-content[^>\n]*>[ \t]*\n?}m, "")

  defp unwrap_fetched(text), do: text

  # --- reading the input ---

  defp string(input, key) when is_map(input) do
    case input[key] do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp string(_, _), do: nil

  @doc "Which lines of a file a Read asked for, in words, or nil for all of it."
  def range(input) do
    case {input["offset"], input["limit"]} do
      {from, count} when is_integer(from) and is_integer(count) ->
        "lines #{from}–#{from + count - 1}"

      {from, _} when is_integer(from) ->
        "from line #{from}"

      {_, count} when is_integer(count) ->
        "first #{count} lines"

      _ ->
        nil
    end
  end

  defp edits("Edit", input), do: edit_pair(input)

  defp edits("MultiEdit", %{"edits" => edits}) when is_list(edits),
    do: Enum.flat_map(edits, &edit_pair/1)

  defp edits("NotebookEdit", input) do
    case string(input, "new_source") do
      nil -> []
      source -> [{"", source}]
    end
  end

  defp edits(_, _), do: []

  defp edit_pair(%{"old_string" => old, "new_string" => new})
       when is_binary(old) and is_binary(new),
       do: [{old, new}]

  defp edit_pair(_), do: []

  defp diff_lines(""), do: []
  defp diff_lines(text), do: text |> clip() |> String.split("\n")

  defp lines(text) do
    case text |> String.split("\n") |> length() do
      1 -> "1 line"
      n -> "#{n} lines"
    end
  end

  # A plan as a list of `{content, status}` (Claude's TodoWrite) or
  # `{step, status}` (an update-plan tool); anything else is not one.
  defp todos(%{"todos" => list}) when is_list(list), do: todo_list(list, "content")
  defp todos(%{"plan" => list}) when is_list(list), do: todo_list(list, "step")
  defp todos(_), do: nil

  defp todo_list(list, key) do
    todos =
      for %{^key => text} = entry <- list,
          is_binary(text),
          do: {text, to_string(entry["status"] || "pending")}

    if todos != [] and length(todos) == length(list), do: todos
  end

  defp todo_mark("completed"), do: "✓"
  defp todo_mark("in_progress"), do: "▸"
  defp todo_mark(_), do: "○"

  defp todo_tone("completed"), do: tone_class(:good)
  defp todo_tone("in_progress"), do: tone_class(:live)
  defp todo_tone(_), do: faint_class()

  defp pairs(input, gist) when is_map(input) do
    input
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] or value == gist end)
    |> Enum.sort_by(fn {key, _} -> to_string(key) end)
    |> Enum.map(fn {key, value} ->
      {to_string(key), value |> value() |> clip(), literal?(to_string(key), value)}
    end)
  end

  defp pairs(_, _), do: []

  # A value is machine text when it is code (anything not a string is shown
  # as JSON), or a path, a command or an address by its name or its look.
  @literal_keys ~w(command cmd path file_path notebook_path cwd dir directory url pattern glob code script)

  defp literal?(_key, value) when not is_binary(value), do: not is_number(value)
  defp literal?(key, _value) when key in @literal_keys, do: true

  defp literal?(_key, value),
    do: String.starts_with?(value, ["/", "~/", "./", "http://", "https://"])

  defp value(value) when is_binary(value), do: value

  defp value(value) do
    case Jason.encode(value) do
      {:ok, json} -> json
      _ -> inspect(value)
    end
  end

  # --- words ---

  defp short(path, keep) do
    parts = Path.split(path)

    if length(parts) > keep,
      do: Path.join(["…" | Enum.take(parts, -keep)]),
      else: path
  end

  defp url_parts(url) do
    case String.split(url, "://", parts: 2) do
      [scheme, rest] when scheme in ["http", "https"] and rest != "" ->
        case Regex.run(~r{\A([^/?#]+)(.*)\z}s, rest) do
          [_, host, tail] -> {host, tail}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp clip(text) when byte_size(text) > @clip, do: String.slice(text, 0, @clip) <> "\n…"
  defp clip(text), do: text

  defp prompt_class(:running), do: tone_class(:live)
  defp prompt_class(:ok), do: tone_class(:good)
  defp prompt_class(:error), do: tone_class(:bad)
  defp prompt_class(_), do: quiet_class()

  defp terminal_out(:error), do: tone_class(:bad)
  defp terminal_out(_), do: soft_class()
end
