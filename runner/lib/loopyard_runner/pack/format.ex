defmodule LoopyardRunner.Pack.Format do
  @moduledoc """
  A pack as bytes: a folder's entries one after another, compressed, with
  what it held and a hash of all of it at the end.

  Before compression (zlib's deflate, a stream) it is:

      "LYPACK1\\n"
      entries, each starting with one byte that says what it is:
        2  a folder   mode::32, mtime::64, name
        3  a file     mode::32, mtime::64, size::64, name, then `size` bytes
        4  a link     mtime::64, name, target
        5  a stop     text: the packing side could not go on, and why
        0  the end    files::64, bytes::64, sha::32 bytes

  A name or target is `length::32` and that many bytes. Names are relative
  to the folder packed, with `/` between parts. The end counts the files
  and links (`files`) and the bytes of the files (`bytes`), and `sha` is
  the SHA-256 of every byte before the end's first byte: a pack that
  arrives with another hash, count or size is not the pack that was sent.

  Erlang's own `:erl_tar` was not used: it wants a file or the whole
  archive as one binary to read from, where this is read as it arrives
  and checked entry by entry before anything is written. Nothing here
  touches a disk; `LoopyardRunner.Pack` does that through its system's
  driver.

  Not kept: owners and groups, extended attributes and flags, hard links
  (each name arrives as a file of its own), a link's own time, and
  anything that is neither a file, a folder nor a link (a socket, a
  device), which the packing side leaves out and names.
  """

  @magic "LYPACK1\n"

  def magic, do: @magic

  def dir(name, mode, mtime), do: [<<2, mode::32, mtime::64>>, str(name)]
  def file(name, mode, mtime, size), do: [<<3, mode::32, mtime::64, size::64>>, str(name)]
  def link(name, target, mtime), do: [<<4, mtime::64>>, str(name), str(target)]
  def stop(text), do: [<<5>>, str(text)]
  def finish(files, bytes, sha), do: <<0, files::64, bytes::64, sha::binary-size(32)>>

  defp str(s), do: [<<byte_size(s)::32>>, s]

  @max_name 4_096

  @doc """
  The next thing in `buffer`: `{entry, rest}`, `:more` when it holds less
  than one, or `:bad`. A file's bytes are not part of its entry: they
  follow it, `size` of them. `consumed` bytes is `byte_size(buffer) -
  byte_size(rest)`.
  """
  def next(<<2, mode::32, mtime::64, n::32, name::binary-size(n), rest::binary>>)
      when n <= @max_name,
      do: {{:dir, name, mode, mtime}, rest}

  def next(<<3, mode::32, mtime::64, size::64, n::32, name::binary-size(n), rest::binary>>)
      when n <= @max_name,
      do: {{:file, name, mode, mtime, size}, rest}

  def next(
        <<4, mtime::64, n::32, name::binary-size(n), t::32, target::binary-size(t), rest::binary>>
      )
      when n <= @max_name and t <= @max_name,
      do: {{:link, name, target, mtime}, rest}

  def next(<<5, n::32, text::binary-size(n), rest::binary>>) when n <= @max_name,
    do: {{:stop, text}, rest}

  def next(<<0, files::64, bytes::64, sha::binary-size(32), rest::binary>>),
    do: {{:finish, files, bytes, sha}, rest}

  def next(<<tag, _::binary>>) when tag not in [0, 2, 3, 4, 5], do: :bad
  def next(<<2, _::32, _::64, n::32, _::binary>>) when n > @max_name, do: :bad
  def next(<<3, _::32, _::64, _::64, n::32, _::binary>>) when n > @max_name, do: :bad
  def next(<<4, _::64, n::32, _::binary>>) when n > @max_name, do: :bad
  def next(<<5, n::32, _::binary>>) when n > @max_name, do: :bad
  # Longer than any whole entry without its bytes could be, and still none.
  def next(buffer) when byte_size(buffer) > 3 * @max_name, do: :bad
  def next(_buffer), do: :more

  @doc """
  Whether `name` may be written under the folder a pack is unpacked into:
  relative, with no part that is empty, `.` or `..`, and nothing a file
  system cannot hold.
  """
  def name?(name) do
    String.valid?(name) and name != "" and byte_size(name) <= @max_name and
      not String.contains?(name, <<0>>) and not String.starts_with?(name, "/") and
      Enum.all?(String.split(name, "/"), &(&1 not in ["", ".", ".."] and byte_size(&1) <= 255))
  end

  @doc """
  Whether a link called `name` pointing at `target` stays inside the
  folder: a relative target that, followed part by part from where the
  link is, never steps above the top. A dangling one inside is fine.
  """
  def inside?(name, target) do
    String.valid?(target) and target != "" and not String.starts_with?(target, "/") and
      not String.contains?(target, <<0>>) and
      climb(String.split(target, "/"), length(String.split(name, "/")) - 1)
  end

  defp climb([], _depth), do: true
  defp climb([part | rest], depth) when part in ["", "."], do: climb(rest, depth)
  defp climb([".." | _rest], 0), do: false
  defp climb([".." | rest], depth), do: climb(rest, depth - 1)
  defp climb([_part | rest], depth), do: climb(rest, depth + 1)
end
