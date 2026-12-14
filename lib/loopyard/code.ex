defmodule Loopyard.Code do
  @moduledoc """
  Code in colour, on the server: a file Claude wrote or changed, a block in
  what it says. Lumis reads it as its language does (Tree-sitter) and names
  each part (`l-keyword`, `l-string`…); the colours are the stylesheet's
  (`assets/css/code.css`), GitHub's light and dark, so one page reads in
  both. Code is never trusted: Lumis writes it out escaped, and anything it
  cannot read is shown escaped as plain lines.

  A language is named, or guessed from a file's name (`lib/a.ex`,
  `Makefile`). One with no parser here is plain text.
  """

  # Past this much, colour is not worth the wait: it is shown plain.
  @most 200_000

  @doc """
  The code as lines of HTML, each one line of the source with its colours,
  nothing around it: for a page to lay out as it likes (numbered, cut short,
  marked as added or removed). Every tag opened in a line is closed in it.
  """
  @spec lines(binary(), binary() | nil) :: [Phoenix.HTML.safe()]
  def lines(code, language) when is_binary(code) do
    code = String.trim_trailing(code, "\n")

    with true <- byte_size(code) <= @most and String.valid?(code),
         {:ok, html} <- colour(code, language),
         [_, inside] <- Regex.run(~r{\A<pre[^>]*><code[^>]*>(.*)</code></pre>\s*\z}s, html) do
      inside
      |> String.split("\n")
      |> Enum.map(&Phoenix.HTML.raw(strip_line(&1)))
    else
      _ -> code |> String.split("\n") |> Enum.map(&Phoenix.HTML.html_escape/1)
    end
  end

  @doc "The code as one block of HTML, its lines joined again: what a `<pre>` holds."
  @spec html(binary(), binary() | nil) :: Phoenix.HTML.safe()
  def html(code, language) do
    code
    |> lines(language)
    |> Enum.map(&Phoenix.HTML.safe_to_string/1)
    |> Enum.join("\n")
    |> Phoenix.HTML.raw()
  end

  @doc """
  The language a file is in, as Lumis knows it, from its name; nil when it
  has none it knows (it is then plain text).
  """
  @spec language(binary() | nil) :: binary() | nil
  def language(nil), do: nil

  def language(name) when is_binary(name) do
    case colour("x", name) do
      {:ok, html} ->
        case Regex.run(~r/class="language-([^"]+)"/, html) do
          [_, "plaintext"] -> nil
          [_, language] -> language
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  Puts the colours into the code blocks of HTML that MDEx wrote: each
  `<pre><code class="language-…">` is read again, from the text it holds, in
  its language. A block with no language is left as it is.
  """
  @spec blocks(binary()) :: binary()
  def blocks(html) when is_binary(html) do
    Regex.replace(
      ~r{<pre><code class="language-([A-Za-z0-9_+#.-]+)">(.*?)</code></pre>}s,
      html,
      fn _all, language, text ->
        code = Phoenix.HTML.safe_to_string(html(unescape(text), language))
        ~s(<pre class="code"><code class="language-#{language}">#{code}</code></pre>)
      end
    )
  end

  @doc """
  Loads the parsers code is most often in, off the boot: the first file in
  each language costs a moment to prepare, which would otherwise fall on
  the first page that shows one.
  """
  def warm do
    Lumis.Languages.async_load(~w(elixir bash diff javascript typescript json css html markdown))
  rescue
    _ -> :ok
  end

  # A line Lumis wrote, out of the span it wraps each line in.
  defp strip_line(line) do
    line
    |> String.replace(~r{\A<span class="l-line" data-line="\d+">}, "")
    |> String.replace_suffix("</span>", "")
  end

  defp colour(code, language) do
    Lumis.highlight(code,
      formatter: {:html_linked, language: language},
      budget: [time_limit: 500]
    )
  rescue
    _ -> :error
  end

  # What MDEx escaped, back to the text it was: `&amp;` last, so an escaped
  # escape stays one. Braces are escaped too, so a block never reads as HEEx.
  defp unescape(text) do
    text
    |> String.replace("&lbrace;", "{")
    |> String.replace("&rbrace;", "}")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&#x27;", "'")
    |> String.replace("&amp;", "&")
  end
end
