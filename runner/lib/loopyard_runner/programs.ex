defmodule LoopyardRunner.Programs do
  @moduledoc """
  The copies of Loopyard on this machine's disk, kept to a few.

  A packed program unpacks itself into a folder named by its build, in the
  user's program data (`rel/`), and every start of that build runs from
  there. `prune/2` takes away what no one needs and is called only once a
  program was called good: on a machine when the server acknowledged it
  (`LoopyardRunner.Upgrade.promote/1`), on a server when it has served for
  a while (`Loopyard.Application`). Kept:

    * the one running now, and the one this VM was started from (a server
      that took new code as it ran is another build by now, and still runs
      the runtime it was started with)
    * those of the program installed, the one before it (`.previous`, what a
      machine is gone back to by hand) and one waiting to be tried
      (`.next`)
    * one more, the newest of the rest
    * any that something still runs from (a runner outlives the server
      that started it; so does a helper)

  Nothing is taken when it cannot be told what runs. A copy taken is
  nothing lost: its program unpacks it again.

  With them go the bundles a program from before layers kept (`kernel/` in
  the runner's folder), and private copies of the runner's helpers no
  process runs (`LoopyardRunner.Pty`).
  """

  require Logger

  @doc """
  The folder unpacked programs are in, or nil when this one is not run from
  such a folder (a checkout): it is only ever told from where this one is.
  """
  def dir do
    root = List.to_string(:code.root_dir())
    build = LoopyardRunner.Upgrade.own()

    if build != nil and File.regular?(Path.join(root, ".unpacked")), do: Path.dirname(root)
  end

  @doc "The program installed as `exe` was called good: `prune/2`, and `tidy/2` of the runner's folder."
  def clean(exe) do
    gone = prune(exe)
    tidy(LoopyardRunner.state_dir())
    if gone != [], do: Logger.info("runner: took away old copies: #{Enum.join(gone, ", ")}")
    :ok
  end

  @doc """
  Take away the copies nobody needs, `exe` being the installed program (or
  nil): the names taken. Options, for tests: `dir`, `own`, `root`, `in_use`.
  """
  def prune(exe, opts \\ []) do
    dir = Keyword.get_lazy(opts, :dir, &dir/0)
    own = Keyword.get_lazy(opts, :own, &LoopyardRunner.Upgrade.own/0)
    in_use = Keyword.get(opts, :in_use, &in_use?/1)

    root = Keyword.get_lazy(opts, :root, fn -> List.to_string(:code.root_dir()) end)

    if is_binary(dir) and is_binary(own) do
      keep = [own, Path.basename(root) | builds(exe)]

      rest =
        for name <- ls(dir),
            name not in keep,
            path = Path.join(dir, name),
            unpacked?(path),
            do: {mtime(path), name}

      # One more, the newest; and none that something runs from.
      for {_, name} <- rest |> Enum.sort(:desc) |> Enum.drop(1),
          path = Path.join(dir, name),
          in_use.(path) == false,
          match?({:ok, _}, File.rm_rf(path)),
          do: name
    else
      []
    end
  end

  @doc """
  Take away, from the runner's folder `home`, what a good stack leaves
  behind: the bundles of a program from before layers, and copies of
  helpers this runner does not carry and nothing runs.
  """
  def tidy(home, opts \\ []) do
    in_use = Keyword.get(opts, :in_use, &in_use?/1)
    if File.dir?(Path.join(home, "layers")), do: File.rm_rf(Path.join(home, "kernel"))

    bin = Path.join(home, "bin")

    mine =
      for name <- ~w(loopyard-keeper loopyard-pty),
          {:ok, path} <- [LoopyardRunner.Pty.helper(name, home, always_copy: true)],
          do: Path.basename(path)

    for name <- ls(bin),
        mine != [] and name not in mine,
        name =~ ~r/\Aloopyard-(keeper|pty)-[0-9a-f]{16}\z/,
        path = Path.join(bin, name),
        in_use.(path) == false,
        :ok == File.rm(path),
        do: name
  end

  # The builds of the installed program, the one before and the next.
  defp builds(nil), do: []

  defp builds(exe) do
    for path <- [exe, LoopyardRunner.Upgrade.previous(exe), LoopyardRunner.Upgrade.next(exe)],
        build = build_of(path),
        do: build
  end

  @doc """
  The build a packed program is, read from its file without running it, or
  nil: `id="…"` near the top of the launcher script, or on a Mac the
  section its native program carries it in (`rel/macos/loopyard.c`).
  """
  def build_of(path) do
    with {:ok, io} <- File.open(path, [:read, :binary, :raw]) do
      try do
        case :file.read(io, 4_096) do
          {:ok, "#!/bin/sh\n" <> _ = head} ->
            named(~r/^id="([A-Za-z0-9._+-]{1,128})"$/m, head)

          # A 64-bit Mach-O file: how many load commands, and their size.
          {:ok, <<0xFEEDFACF::little-32, _::binary-12, n::little-32, size::little-32, _::binary>>}
          when size <= 65_536 ->
            with {:ok, commands} <- :file.pread(io, 32, size),
                 {at, size} when size <= 128 <- build_section(commands, n),
                 {:ok, build} <- :file.pread(io, at, size),
                 do: named(~r/\A([A-Za-z0-9._+-]{1,128})\z/, build),
                 else: (_ -> nil)

          _ ->
            nil
        end
      after
        File.close(io)
      end
    else
      _ -> nil
    end
  end

  # Where `__LOOPYARD,__build` is in the file, `{offset, size}`, looked for
  # in the load commands (a segment is kind 0x19, 72 bytes, then its
  # sections, 80 bytes each).
  defp build_section(_commands, 0), do: nil

  defp build_section(<<kind::little-32, size::little-32, _::binary>> = commands, n)
       when size >= 8 and size <= byte_size(commands) do
    <<command::binary-size(^size), rest::binary>> = commands

    found =
      with 0x19 <- kind,
           <<_::binary-72, sections::binary>> <- command do
        for(<<section::binary-80 <- sections>>, do: section)
        |> Enum.find_value(fn
          <<"__build", 0::72, "__LOOPYARD", 0::48, _addr::64, size::little-64, at::little-32,
            _::binary>> ->
            {at, size}

          _ ->
            nil
        end)
      else
        _ -> nil
      end

    found || build_section(rest, n - 1)
  end

  defp build_section(_commands, _n), do: nil

  defp named(pattern, text) do
    case Regex.run(pattern, text) do
      [_, build] -> build
      _ -> nil
    end
  end

  # A copy whole, or one cut short an hour ago or more.
  defp unpacked?(path) do
    match?({:ok, %File.Stat{type: :directory}}, File.lstat(path)) and
      (File.regular?(Path.join(path, ".unpacked")) or
         (String.starts_with?(Path.basename(path), ".unpacking-") and
            System.os_time(:second) - mtime(path) > 3_600))
  end

  # Whether a process of this user's has `path` in its command line; nil
  # when that cannot be told.
  defp in_use?(path) do
    case System.find_executable("pgrep") do
      nil ->
        nil

      pgrep ->
        case System.cmd(pgrep, ["-f", escape(path)], stderr_to_stdout: true) do
          {_, 0} -> true
          {_, 1} -> false
          _ -> nil
        end
    end
  end

  # For pgrep, whose patterns are POSIX's, not Elixir's.
  defp escape(text), do: String.replace(text, ~r/[.\[\](){}*+?^$|\\]/, "\\\\\\0")

  defp ls(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      _ -> []
    end
  end

  defp mtime(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: at}} -> at
      _ -> 0
    end
  end
end
