defmodule Loopyard.Builds do
  @moduledoc """
  The programs this server hands to machines, and which build each is.

  A program is the packed `loopyard` file for a kind of machine
  (`loopyard-macos-arm64` and so on): one kept in the home's `downloads/`
  folder, or this server's own file for its own kind. Its build is the name
  its launcher unpacks it under (`id="…"` near its top, `rel/launcher.sh`),
  the same name the program says of itself (`LOOPYARD_BUILD`), so a
  machine's runner and this server compare builds by the same words.

  Offered over the machine link (`Loopyard.Machines`, `{:run_build, …}`):
  the build, its size and its SHA-256, worked out once per file (a 24 MB
  program takes a moment) and kept while the file is unchanged. A runner
  pulls it a part at a time by that hash (`part/2`), read from the file at
  that place, so no more than a part is held here.
  """

  @programs ~w(loopyard-macos-arm64 loopyard-macos-x86_64 loopyard-linux-arm64 loopyard-linux-x86_64)
  @part LoopyardRunner.Upgrade.part_bytes()

  @doc "The kinds of program a server can hand out."
  def programs, do: @programs

  @doc "This server's own build, as its launcher named it; nil from a checkout."
  def own, do: LoopyardRunner.Upgrade.own()

  @doc "The file for `program` this server can hand out, or nil."
  def file(program) do
    kept = Loopyard.path(["downloads", program])
    own = System.get_env("LOOPYARD_EXE")

    cond do
      program not in @programs ->
        nil

      File.regular?(kept) ->
        kept

      program == LoopyardRunner.Update.build_name() and is_binary(own) and File.regular?(own) ->
        own

      true ->
        nil
    end
  end

  @doc """
  What this server offers a machine running `program`: `%{build:, sha:,
  size:}`, or nil when it has no such program or cannot tell its build.
  """
  def offer(program) when is_binary(program) do
    with path when is_binary(path) <- file(program),
         {:ok, %File.Stat{size: size, mtime: mtime}} <- File.stat(path, time: :posix) do
      key = {path, size, mtime}

      case :persistent_term.get({__MODULE__, path}, nil) do
        {^key, offer} -> offer
        _ -> study(path, key)
      end
    else
      _ -> nil
    end
  end

  def offer(_program), do: nil

  defp study(path, {_path, size, _mtime} = key) do
    with build when is_binary(build) <- build_of(path),
         sha when is_binary(sha) <- LoopyardRunner.Upgrade.hash(path) do
      offer = %{build: build, sha: sha, size: size, path: path}
      :persistent_term.put({__MODULE__, path}, {key, offer})
      offer
    else
      _ -> nil
    end
  end

  @doc "The build a packed program says it is, from its launcher; nil for anything else."
  def build_of(path) do
    with {:ok, io} <- File.open(path, [:read, :binary, :raw]) do
      head =
        try do
          case :file.read(io, 4_096) do
            {:ok, head} -> head
            _ -> ""
          end
        after
          File.close(io)
        end

      with "#!/bin/sh\n" <> _ <- head,
           [_, build] <- Regex.run(~r/^id="([A-Za-z0-9._+-]{1,128})"$/m, head),
           do: build,
           else: (_ -> nil)
    else
      _ -> nil
    end
  end

  @doc """
  Part `n` of the build with hash `sha`: `{:ok, bytes}`, or
  `{:error, :unknown_build}` when no program here has that hash now.
  """
  def part(sha, n) when is_binary(sha) and is_integer(n) and n >= 0 do
    offered =
      Enum.find_value(@programs, fn program ->
        case offer(program) do
          %{sha: ^sha} = offer -> offer
          _ -> nil
        end
      end)

    with %{path: path, size: size} when n * @part < size <- offered,
         {:ok, io} <- File.open(path, [:read, :binary, :raw]) do
      try do
        case :file.pread(io, n * @part, @part) do
          {:ok, bytes} -> {:ok, bytes}
          _ -> {:error, :unknown_build}
        end
      after
        File.close(io)
      end
    else
      _ -> {:error, :unknown_build}
    end
  end

  def part(_sha, _n), do: {:error, :unknown_build}
end
