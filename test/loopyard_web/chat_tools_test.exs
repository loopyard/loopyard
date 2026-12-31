defmodule LoopyardWeb.ChatToolsTest do
  # Each tool is drawn by a renderer of its own inside one frame; these read
  # what each puts on the page.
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

  defp draw(item), do: render_component(&LoopyardWeb.Chat.item/1, item: item, base: "/agents/a1")

  # The words on the page, tags taken out.
  defp words(html), do: html |> String.replace(~r/<[^>]*>/, "") |> String.replace(~r/\s+/, " ")

  test "a sent PDF opens in the app viewer and keeps the browser link" do
    item = %{
      id: "file",
      kind: :user,
      text: "",
      images: [],
      files: [%{name: "Notes.pdf", sha: "abc123"}]
    }

    assert draw(item) =~ ~s(target="_blank")

    html =
      render_component(&LoopyardWeb.Chat.item/1,
        item: item,
        base: "/agents/a1",
        pictures: "preview"
      )

    assert html =~ ~s(href="/agents/a1/artifacts/abc123")
    refute html =~ "target="
    refute html =~ "download="
  end

  test "only nested replies get the sub-agent rule" do
    reply = %{kind: :text, text: "Ready", parent: nil}
    refute draw(reply) =~ "chat-nested"
    assert draw(%{reply | parent: "task"}) =~ "chat-nested"
  end

  test "Bash is a terminal: the prompt and the command, then what it printed, with no JSON" do
    html =
      draw(
        tool("Bash", %{"command" => "ls -la", "description" => "List files"}, %{
          output: "a.txt\nb.txt"
        })
      )

    assert html =~ "terminal"
    # Its line says what it was for; the command and what it printed follow.
    assert words(html) =~ "Bash List files"
    assert words(html) =~ "$ ls -la"
    assert words(html) =~ "a.txt" and words(html) =~ "b.txt"
    refute html =~ "{"
    refute html =~ "&quot;command&quot;"
  end

  test "a running Bash shows its cursor; a failed one is said in red; a background one says so" do
    running =
      draw(
        tool("Bash", %{"command" => "sleep 5", "run_in_background" => true}, %{status: :running})
      )

    assert running =~ "terminal-cursor"
    assert running =~ "in the background"

    failed = draw(tool("Bash", %{"command" => "false"}, %{status: :error, output: "Exit code 1"}))
    assert failed =~ "text-brand-rose-bright"
    refute failed =~ "terminal-cursor"
  end

  test "WebFetch links its address and says its prompt as a sentence, not JSON" do
    html =
      draw(
        tool(
          "WebFetch",
          %{"url" => "https://example.com/docs?x=1", "prompt" => "Summarise it"},
          %{
            output: "<fetched-web-content>\nThe page says hello.\n</fetched-web-content>"
          }
        )
      )

    assert html =~ ~s(href="https://example.com/docs?x=1")
    assert html =~ ~s(rel="noopener noreferrer")
    assert html =~ ~s(target="_blank")
    assert html =~ "Summarise it"
    assert html =~ "The page says hello."
    refute html =~ "fetched-web-content"
    refute html =~ "&quot;prompt&quot;"
  end

  test "an address that is not http or https is never a link" do
    html = draw(tool("WebFetch", %{"url" => "javascript:alert(1)"}))
    refute html =~ "href=\"javascript"
    assert html =~ "javascript:alert(1)"
  end

  test "a Read whose output is PNG bytes is not shown, and none of the bytes are" do
    bytes = "     1\t�PNG\r\n\u001A\n\u0000\u0000\u0000\rIHDR���"
    html = draw(tool("Read", %{"file_path" => "/work/app/priv/logo.png"}, %{output: bytes}))

    assert html =~ "not shown"
    refute html =~ "IHDR"
    refute html =~ "PNG"
    assert html =~ "logo.png"
  end

  test "a Read with an image shows the image and not the text" do
    html =
      draw(
        tool("Read", %{"file_path" => "/work/shot.png"}, %{
          output: "the text of the read",
          images: [%{sha: "abc123", media_type: "image/png"}]
        })
      )

    # Drawn from a copy the size the screen needs, not the original.
    assert html =~ ~s(src="/agents/a1/artifacts/abc123?w=960")
    refute html =~ "the text of the read"
  end

  test "Quick Look grids use one keyed lazy img per distinct artifact" do
    a = %{sha: "first", width: 1200, height: 2400}
    b = %{sha: "second", width: 2200, height: 1300}
    item = tool("Read", %{"file_path" => "shot.png"}, %{images: [a, a, b]})

    html =
      render_component(&LoopyardWeb.Chat.item/1,
        item: item,
        base: "/agents/a1",
        pictures: "preview"
      )

    grid = html |> LazyHTML.from_fragment() |> LazyHTML.query("[data-pictures='2']")

    assert grid |> LazyHTML.query("[data-pictures] img") |> LazyHTML.attribute("id") == [
             "i-t-tool_1-pictures-first",
             "i-t-tool_1-pictures-second"
           ]

    # Each stands in a cell of its own, keyed as it is, with the way to
    # reply to it: the press on the picture itself is the viewer's.
    assert grid |> LazyHTML.query("[data-pictures] > div") |> LazyHTML.attribute("id") == [
             "i-t-tool_1-pictures-first-cell",
             "i-t-tool_1-pictures-second-cell"
           ]

    assert grid |> LazyHTML.query("a[data-picture-reply]") |> LazyHTML.attribute("href") == [
             "/agents/a1/pictures/first/reply",
             "/agents/a1/pictures/second/reply"
           ]

    assert grid
           |> LazyHTML.query("img[loading=lazy][decoding=async][sizes='8rem']")
           |> LazyHTML.attribute("src") == [
             "/agents/a1/artifacts/first?w=480",
             "/agents/a1/artifacts/second?w=480"
           ]

    assert html =~ "/artifacts/first?w=160 160w"
    assert html =~ "/artifacts/first?w=320 320w"
    assert html =~ "/artifacts/first?w=640 640w"
    assert html =~ "/artifacts/first 1200w"
  end

  test "a small picture offers its true size to Quick Look" do
    item = tool("Read", %{}, %{images: [%{sha: "small", width: 300, height: 450}]})

    html =
      render_component(&LoopyardWeb.Chat.item/1,
        item: item,
        base: "/agents/a1",
        pictures: "preview"
      )

    assert LazyHTML.from_fragment(html) |> LazyHTML.query("img") |> LazyHTML.attribute("srcset") ==
             ["/agents/a1/artifacts/small?w=160 160w, /agents/a1/artifacts/small 300w"]
  end

  test "a Read of text is the file's own lines, in colour, and says the range" do
    html =
      draw(
        tool("Read", %{"file_path" => "/a/b/c/d/e.ex", "offset" => 10, "limit" => 5}, %{
          output: "    10\tdefmodule E do"
        })
      )

    # The numbers Read put before each line are not the file's: the range says where.
    assert words(html) =~ "defmodule E do"
    refute html =~ "10\t"
    assert html =~ "lines 10–14"
    assert html =~ ~s(title="/a/b/c/d/e.ex")
  end

  test "an Edit is a before and after" do
    html =
      draw(
        tool("Edit", %{
          "file_path" => "/x/y.ex",
          "old_string" => "old line",
          "new_string" => "new line"
        })
      )

    assert html =~ "bg-brand-rose/10"
    assert html =~ "bg-brand-moss/10"
    assert words(html) =~ "-old line"
    assert words(html) =~ "+new line"
  end

  test "a todo list is drawn as items with their marks" do
    todos = [
      %{"content" => "Write it", "status" => "completed"},
      %{"content" => "Test it", "status" => "in_progress"}
    ]

    html = draw(tool("TodoWrite", %{"todos" => todos}))
    assert html =~ "Write it"
    assert html =~ "✓"
    refute html =~ "&quot;content&quot;"
  end

  test "an MCP tool shows its own name, its server quietly beside it" do
    html = draw(tool("mcp__github__create_issue", %{"title" => "Bug"}))
    assert html =~ "create_issue"
    assert html =~ "github"
    refute html =~ "mcp__"
  end

  test "an unknown tool falls back to names and values, then its output as text" do
    html =
      draw(
        tool("Frobnicate", %{"level" => 3, "target" => "the widget", "opts" => %{"a" => 1}}, %{
          output: "frobnicated"
        })
      )

    assert html =~ "<dl"
    assert html =~ "<dt"
    assert html =~ "level"
    assert html =~ "the widget"
    assert html =~ "{&quot;a&quot;:1}"
    assert html =~ "frobnicated"
    refute html =~ "\"level\": 3"
  end

  test "output is never marked safe" do
    html = draw(tool("Bash", %{"command" => "echo"}, %{output: "<script>alert(1)</script>"}))
    refute html =~ "<script>"
  end
end
