defmodule Loopyard.Agents.Line do
  @moduledoc """
  A line a process printed, made into text.

  A process started with no locale (launchd starts them so) printed through
  a Latin-1 device until 2026-12-20: "·" came out as the single byte 0xB7,
  which is not text, and anything past U+00FF as the Erlang escape
  `\\x{2019}`, which is not JSON. Neither can be kept as it came, and both
  say exactly what they meant, so they are given back as the characters
  they were. Whatever is still not text after that is replaced, never
  refused.
  """

  @doc "The line as UTF-8 text."
  def clean(line) when is_binary(line) do
    line = if String.valid?(line), do: line, else: latin1_bytes(line)
    if line =~ "\\x{", do: escapes(line), else: line
  end

  # Valid text stays as it is; each byte that is not part of any becomes the
  # Latin-1 character with that number.
  defp latin1_bytes(line) do
    line
    |> String.chunk(:valid)
    |> Enum.map_join(fn chunk ->
      if String.valid?(chunk), do: chunk, else: :unicode.characters_to_binary(chunk, :latin1)
    end)
  end

  # `\x{2019}` is the character, inside a JSON string: say it the way JSON does.
  defp escapes(line) do
    Regex.replace(~r/\\x\{([0-9A-Fa-f]{1,6})\}/, line, fn all, hex ->
      case Integer.parse(hex, 16) do
        {code, ""} when code in 0..0x10FFFF and code not in 0xD800..0xDFFF -> json(code)
        _ -> all
      end
    end)
  end

  defp json(code) when code < 0x10000, do: "\\u" <> pad(code)

  defp json(code) do
    code = code - 0x10000

    "\\u" <>
      pad(0xD800 + Bitwise.bsr(code, 10)) <> "\\u" <> pad(0xDC00 + Bitwise.band(code, 0x3FF))
  end

  defp pad(code), do: code |> Integer.to_string(16) |> String.pad_leading(4, "0")
end
