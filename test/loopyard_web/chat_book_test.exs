defmodule LoopyardWeb.ChatBookTest do
  # A step opened on its own page is written out like a programming book
  # (`Chat.Book`): a command is a block with its `$` and its output, a file
  # written is its code in colour, a change is the change. These read what
  # each puts on the page; the colours are Lumis's (`Loopyard.Code`).
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  defp tool(name, input, fields \\ %{}) do
    Map.merge(
      %{
        id: "t:tool_1",
        kind: :tool,
        name: name,
        input: input,
        status: :ok,
        output: nil,
        images: [],
        parent: nil,
        task: nil
      },
      fields
    )
  end

  defp book(item),
    do: render_component(&LoopyardWeb.Chat.item/1, item: item, base: "/agents/a1", book: true)

  defp words(html), do: html |> String.replace(~r/<[^>]*>/, "") |> String.replace(~r/\s+/, " ")

  test "a command is one block: the prompt, the command in colour, then what it printed, with no card and nothing folded" do
    html =
      book(tool("Bash", %{"command" => "mix test --failed"}, %{output: "3 tests, 0 failures"}))

    assert html =~ ~s(data-book="terminal")
    assert words(html) =~ "$ mix test --failed"
    assert words(html) =~ "3 tests, 0 failures"
    # The command is read as a shell reads it.
    assert html =~ ~s(class="l-)
    refute html =~ "<details"
    refute html =~ "<summary"
    refute html =~ "shadow-sm"
  end

  test "a block's lines are kept exactly: no indenting from the page and blank lines hold" do
    html =
      book(tool("Bash", %{"command" => "make"}, %{output: "one\n\nthree"}))

    # Each line is its own element that keeps its spaces; nothing between
    # them may, or the page's own indenting shows inside the block.
    refute html =~ ~r/class="[^"]*whitespace-pre[^"]*"[^>]*>\s+[^\s<]/
    refute html =~ ~r/class="[^"]*whitespace-pre[^"]*"[^>]*>\s*<(div|p|details)/
    assert html =~ ~r/>\$ <\/span>/
    assert html =~ ~r/whitespace-pre-wrap">\n<\/div>/
  end

  test "a command that printed nothing ends at its command" do
    html = book(tool("Bash", %{"command" => "true"}, %{output: "\n"}))
    # The one line in the block is the command.
    assert length(String.split(html, "whitespace-pre-wrap")) == 2
  end

  test "long output shows its end, and the lines before it are a press away in the page" do
    output = Enum.map_join(1..200, "\n", &"line #{&1}")
    html = book(tool("Bash", %{"command" => "make"}, %{output: output}))

    assert html =~ "Show 160 earlier lines"
    [earlier, shown] = String.split(html, "</details>", parts: 2)
    assert earlier =~ "line 1<" and earlier =~ "line 160<"
    assert shown =~ "line 161<" and shown =~ "line 200<"
    refute shown =~ "line 160<"
  end

  test "a file written is its code in colour, in the file's language, from the top" do
    code = Enum.map_join(1..100, "\n", &"def f#{&1}(x), do: x + #{&1}")

    html =
      book(tool("Write", %{"file_path" => "/repo/lib/thing.ex", "content" => code}))

    assert words(html) =~ "…/repo/lib/thing.ex"
    assert words(html) =~ "wrote 100 lines"
    assert html =~ ~s(class="l-keyword)
    assert html =~ "Show 60 more lines"
    [first, _rest] = String.split(html, "<details", parts: 2)
    assert words(first) =~ "def f40(x)"
    refute words(first) =~ "def f41(x)"
  end

  test "a change is the change: lines both sides share, then what went and what came, each in colour" do
    old = "defmodule A do\n  def x, do: 1\nend\n"
    new = "defmodule A do\n  def x, do: 2\n  def y, do: 3\nend\n"

    html =
      book(tool("Edit", %{"file_path" => "/r/a.ex", "old_string" => old, "new_string" => new}))

    rows =
      Regex.scan(
        ~r{aria-label="(removed|added)"[^>]*>([-+])</span><code[^>]*>(.*?)</code>}s,
        html
      )
      |> Enum.map(fn [_, label, sign, code] -> {label, sign, words(code)} end)

    assert rows == [
             {"removed", "-", " def x, do: 1"},
             {"added", "+", " def x, do: 2"},
             {"added", "+", " def y, do: 3"}
           ]

    assert words(html) =~ "defmodule A do"
    assert html =~ ~s(class="l-keyword)
    assert html =~ ~s(data-book="diff")
  end

  test "a MultiEdit is each of its changes" do
    html =
      book(
        tool("MultiEdit", %{
          "file_path" => "/r/a.js",
          "edits" => [
            %{"old_string" => "let a = 1", "new_string" => "const a = 1"},
            %{"old_string" => "let b = 2", "new_string" => "const b = 2"}
          ]
        })
      )

    assert words(html) =~ "2 changes"
    assert length(Regex.scan(~r/data-book="diff"/, html)) == 2
  end

  test "a file read is its code, without the numbers and the notes Read adds for Claude" do
    output =
      "     1→import os\n     2→print(os.getcwd())\n\n<system-reminder>be careful</system-reminder>"

    html = book(tool("Read", %{"file_path" => "/r/x.py"}, %{output: output}))

    assert words(html) =~ "import os"
    refute html =~ "→"
    refute html =~ "be careful"
    assert html =~ ~s(class="l-)
  end

  test "what a tool printed is never marked safe, in colour or not" do
    html =
      book(
        tool("Bash", %{"command" => "echo '<script>alert(1)</script>'"}, %{
          output: "<img src=x onerror=alert(1)>"
        })
      )

    refute html =~ "<script>"
    refute html =~ "<img src=x"
    assert html =~ "&lt;img src=x"

    write =
      book(tool("Write", %{"file_path" => "/r/a.html", "content" => "<script>alert(1)</script>"}))

    refute write =~ "<script>"
  end

  test "a thought is said, quietly, not folded" do
    html =
      render_component(&LoopyardWeb.Chat.item/1,
        item: %{id: "th1", kind: :thinking, text: "considering it"},
        base: "/agents/a1",
        book: true
      )

    assert html =~ "considering it"
    refute html =~ "<details"
  end

  @tag :harness_browser
  test "transcript line spacing and window links with a pointer, keyboard and touch" do
    task = %{agent: false, summary: "Background tests", status: "completed"}
    step = tool("Bash", %{"command" => "mix test"}, %{task: task})

    text = """
    Use `x` here.

    ```elixir
    x = 1

    x + 1
    ```

    ```
    #{String.duplicate("abc", 50)}
    ```
    """

    html =
      render_component(&LoopyardWeb.Chat.items/1,
        id: "items",
        base: "/agents/a1",
        link: true,
        items: [
          {"stack", LoopyardWeb.Chat.Stack.new(step)},
          {"reply", %{kind: :text, text: text}}
        ]
      )

    {output, status} =
      System.cmd("node", ["test/transcript.mjs"],
        env: [{"TRANSCRIPT_HTML", html}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end

  test "a step still going in the conversation opens in a window of its own, as every step's row does" do
    running =
      tool("Bash", %{"command" => "sleep 9"}, %{
        id: "tool_9",
        tool: "Bash",
        gist: "sleep 9",
        literal: true,
        status: :running
      })

    html =
      render_component(&LoopyardWeb.Chat.item/1,
        item: %{id: "s1", kind: :stack, key: "k1", steps: [running], images: []},
        base: "/agents/a1",
        at: "/agents/a1/items/s1"
      )

    assert html =~ ~s(href="/agents/a1/turns/k1")
    assert html =~ ~s(href="/agents/a1/items/tool_9")
    assert length(Regex.scan(~r/data-shell="window"/, html)) == 2
    assert length(Regex.scan(~r/target="_blank"/, html)) == 2
  end
end

defmodule Loopyard.CodeTest do
  use ExUnit.Case, async: true

  test "code is in colour in its language, named or guessed from the file" do
    [line] = Loopyard.Code.lines("def x, do: :ok", "elixir")
    assert Phoenix.HTML.safe_to_string(line) =~ ~s(<span class="l-keyword)
    assert Loopyard.Code.language("lib/a.ex") == "elixir"
    assert Loopyard.Code.language("Makefile") == "make"
    assert Loopyard.Code.language("notes.unknown-kind") == nil
  end

  test "each line closes what it opens, so lines can be laid out apart" do
    lines =
      Loopyard.Code.lines(~s(@doc """\nmany\nlines\n"""\ndef x, do: 1), "elixir")
      |> Enum.map(&Phoenix.HTML.safe_to_string/1)

    assert length(lines) == 5

    for line <- lines,
        do: assert(length(Regex.scan(~r/<span/, line)) == length(Regex.scan(~r/<\/span>/, line)))
  end

  test "code in a language with no parser here is plain, and escaped" do
    lines = Loopyard.Code.lines("<b>bold</b>\nnext", "no-such-language")
    assert Enum.map(lines, &Phoenix.HTML.safe_to_string/1) == ["&lt;b&gt;bold&lt;/b&gt;", "next"]
  end

  test "a code block's braces are read as code, not as escapes" do
    html =
      Loopyard.Markdown.to_html("```elixir\nx = %{a: 1}\n```\n") |> Phoenix.HTML.safe_to_string()

    refute html =~ "lbrace"
    assert html =~ ~s(<span class="l-punctuation-bracket">{</span>)
  end

  test "a code block in what Claude writes is in colour; one with no language is left as it is; neither lets markup through" do
    html =
      Loopyard.Markdown.to_html(
        "```elixir\nx = \"<script>\" && 1\n```\n\n```\n<i>plain</i>\n```\n"
      )
      |> Phoenix.HTML.safe_to_string()

    assert html =~ ~s(<pre class="code"><code class="language-elixir">)
    assert html =~ ~s(class="l-string)
    assert html =~ "&lt;script&gt;"
    refute html =~ "<script>"
    assert html =~ "<pre><code>&lt;i&gt;plain&lt;/i&gt;"
  end
end
