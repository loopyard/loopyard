defmodule LoopyardRunner.Pack.Driver do
  @moduledoc """
  What packing and unpacking a folder ask of the system they run on
  (`LoopyardRunner.Pack`): reading what a name is without following it,
  making a link, putting a mode and a time on what was written, writing,
  and how much room a disk has. One small module per system, listed in
  its profile (`LoopyardRunner.Systems`) as the way of the `"pack"`
  ability.

    * `Posix`: macOS and Linux. Built and run on macOS; the same code
      runs on Linux (the calls are Erlang's own, none is a Mac's), not
      yet run there.
    * `Windows`: shaped, and says it is not available. What differs
      there: a link needs a privilege or developer mode, and a link to a
      folder is another kind than one to a file; there are no mode bits
      (only read-only), so the executable bit is lost; paths past 260
      characters need the `\\\\?\\` form; names may not hold `< > : " | ? *`
      or end in a dot or a space, and differ only by case clash; and a
      file open elsewhere cannot be renamed over.
  """

  @type stat :: %{
          type: :file | :dir | :link | :other,
          mode: integer,
          mtime: integer,
          size: integer
        }

  @callback available?() :: boolean()
  @callback lstat(String.t()) :: {:ok, stat} | {:error, term}
  @callback read_link(String.t()) :: {:ok, String.t()} | {:error, term}
  @callback make_link(target :: String.t(), at :: String.t()) :: :ok | {:error, term}
  @callback set(path :: String.t(), mode :: integer, mtime :: integer) :: :ok | {:error, term}
  @callback write(File.io_device(), iodata) :: :ok | {:error, term}
  @callback free(path :: String.t()) :: non_neg_integer | nil

  defmodule Posix do
    @moduledoc "macOS and Linux: see `LoopyardRunner.Pack.Driver`."
    @behaviour LoopyardRunner.Pack.Driver

    @impl true
    def available?, do: true

    @impl true
    def lstat(path) do
      with {:ok, s} <- File.lstat(path, time: :posix) do
        type =
          case s.type do
            :regular -> :file
            :directory -> :dir
            :symlink -> :link
            _ -> :other
          end

        {:ok, %{type: type, mode: Bitwise.band(s.mode, 0o7777), mtime: s.mtime, size: s.size}}
      end
    end

    @impl true
    def read_link(path), do: File.read_link(path)

    @impl true
    def make_link(target, at), do: File.ln_s(target, at)

    @impl true
    def set(path, mode, mtime) do
      with :ok <- File.chmod(path, mode), do: File.touch(path, mtime)
    end

    @impl true
    # `:file.write/2` and not `IO.binwrite/2`, which raises on a full disk
    # where this must answer `{:error, :enospc}`.
    def write(io, data), do: :file.write(io, data)

    # What a program may still write where `path` is (or will be).
    @impl true
    def free(path) do
      case LoopyardRunner.OS.disk(existing(path)) do
        %{"disk_free_kb" => kb} -> kb * 1024
        _ -> nil
      end
    end

    defp existing(path) do
      if File.exists?(path) or path in ["/", "."], do: path, else: existing(Path.dirname(path))
    end
  end

  defmodule Windows do
    @moduledoc "Not built yet: see `LoopyardRunner.Pack.Driver` for what differs."
    @behaviour LoopyardRunner.Pack.Driver
    @impl true
    def available?, do: false
    @impl true
    def lstat(_path), do: {:error, :unsupported}
    @impl true
    def read_link(_path), do: {:error, :unsupported}
    @impl true
    def make_link(_target, _at), do: {:error, :unsupported}
    @impl true
    def set(_path, _mode, _mtime), do: {:error, :unsupported}
    @impl true
    def write(_io, _data), do: {:error, :unsupported}
    @impl true
    def free(_path), do: nil
  end
end
