defmodule LoopyardRunner.Pack.Format do
  @moduledoc """
  A pack as bytes: first a list of everything the folder holds, then the
  bytes of the files the other machine does not have yet.

  Before compression (zlib's deflate, one stream) it is:

      "LYPACK2\\n"
      the list, each entry starting with one byte that says what it is:
        2  a folder   mode::32, mtime::64, name
        3  a file     mode::32, mtime::64, size::64, sha::32 bytes, name
        4  a link     mtime::64, name, target
        0  its end    files::64, bytes::64, sha::32 bytes
      then, for each file that is asked for, in the list's order:
        6  a file     which::32 (the first file listed is 0), from::64
        7  some of it length::32, and that many bytes (as many as it takes)
      and at the very end:
        8  all of it was sent

      5  a stop, anywhere: text. The packing side cannot go on, and why.

  After the list the packing side waits for one line of JSON from the other:
  what of the list it has (`LoopyardRunner.Pack.Receiver`).

  A name or target is `length::32` and that many bytes. Names are relative
  to the folder packed, with `/` between parts. The end of the list counts
  the files and links (`files`) and the bytes of the files (`bytes`), and
  its `sha` is the SHA-256 of every byte before it: that hash stands for the
  whole pack, since each file's own is in it.

  Erlang's own `:erl_tar` was not used: it wants a file or the whole
  archive as one binary to read from, where this is read as it arrives
  and checked before anything is written. Nothing here touches a disk;
  `LoopyardRunner.Pack` does that through its system's driver.

  Not kept: owners and groups, extended attributes and flags, hard links
  (each name arrives as a file of its own), a link's own time, and
  anything that is neither a file, a folder nor a link (a socket, a
  device), which the packing side leaves out and names.
  """

  @magic "LYPACK2\n"
  @max_name 4_096
  @max_some 1_048_576

  def magic, do: @magic

  def dir(name, mode, mtime), do: [<<2, mode::32, mtime::signed-64>>, str(name)]

  def file(name, mode, mtime, size, sha),
    do: [<<3, mode::32, mtime::signed-64, size::64, sha::binary-size(32)>>, str(name)]

  def link(name, target, mtime), do: [<<4, mtime::signed-64>>, str(name), str(target)]
  def listed(files, bytes, sha), do: <<0, files::64, bytes::64, sha::binary-size(32)>>
  def stop(text), do: [<<5>>, str(text)]
  def start(which, from), do: <<6, which::32, from::64>>
  def some(bytes), do: [<<7>>, str(bytes)]
  def finish, do: <<8>>

  defp str(s), do: [<<byte_size(s)::32>>, s]

  @doc """
  The next thing in `buffer`: `{entry, rest}`, `:more` when it holds less
  than one, or `:bad`.
  """
  def next(<<2, mode::32, mtime::signed-64, n::32, name::binary-size(n), rest::binary>>)
      when n <= @max_name,
      do: {{:dir, name, mode, mtime}, rest}

  def next(
        <<3, mode::32, mtime::signed-64, size::64, sha::binary-size(32), n::32,
          name::binary-size(n), rest::binary>>
      )
      when n <= @max_name,
      do: {{:file, name, mode, mtime, size, sha}, rest}

  def next(
        <<4, mtime::signed-64, n::32, name::binary-size(n), t::32, target::binary-size(t),
          rest::binary>>
      )
      when n <= @max_name and t <= @max_name,
      do: {{:link, name, target, mtime}, rest}

  def next(<<0, files::64, bytes::64, sha::binary-size(32), rest::binary>>),
    do: {{:listed, files, bytes, sha}, rest}

  def next(<<5, n::32, text::binary-size(n), rest::binary>>) when n <= @max_name,
    do: {{:stop, text}, rest}

  def next(<<6, which::32, from::64, rest::binary>>), do: {{:start, which, from}, rest}

  def next(<<7, n::32, bytes::binary-size(n), rest::binary>>) when n <= @max_some,
    do: {{:some, bytes}, rest}

  def next(<<8, rest::binary>>), do: {:finish, rest}

  def next(<<tag, _::binary>>) when tag not in [0, 2, 3, 4, 5, 6, 7, 8], do: :bad
  def next(<<7, n::32, _::binary>>) when n > @max_some, do: :bad
  def next(<<7, _::binary>>), do: :more
  # Longer than any other could be, and still none.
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
  link is, never steps above the top. A dangling one inside is fine. It may
  only climb at its beginning, where what is above it is a folder: after a
  name, `..` is above whatever that name leads to, and another link there
  could have it lead outside.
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
  defp climb(rest, _depth), do: ".." not in rest
end
