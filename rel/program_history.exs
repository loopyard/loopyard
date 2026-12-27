# How often a machine would have had to take a new program, from history:
#
#     elixir rel/program_history.exs [COMMITS] [BRANCH]     (60, main)
#
# For each commit on BRANCH, first parents only, the inputs of a machine's
# program: the files whose modules its build names, and the versions of
# what else it carries. A commit that changes one of them counts, a comment
# too, so this is the most there could be. Files from before the boot layer
# was split off (2026-12-24) are counted where their code is now.
[count, branch] =
  case System.argv() do
    [n, branch] -> [String.to_integer(n), branch]
    [n] -> [String.to_integer(n), "main"]
    [] -> [60, "main"]
  end

git = fn args -> "git" |> System.cmd(args) |> elem(0) end

# As it was: every module of Keel, the kernel and Tether, and telemetry.
before = fn path -> path =~ ~r{^(keel/lib|kernel/lib)/} end

# As it is: the boot layer's own.
boot = fn path ->
  path in ~w(keel/lib/keel.ex keel/lib/keel/store.ex keel/lib/keel/loader.ex
             keel/lib/keel/local.ex keel/lib/keel/state.ex keel/lib/keel/stack.ex
             keel/lib/keel/node.ex kernel/lib/loopyard_kernel.ex
             kernel/lib/loopyard_kernel/application.ex)
end

lock = fn commit, app ->
  case Regex.run(~r/"#{app}": \{:(?:hex|git), [^,]+, "([^"]+)"/, git.(["show", "#{commit}:mix.lock"])) do
    [_, version] -> version
    _ -> nil
  end
end

inputs = fn commit ->
  files =
    for line <- String.split(git.(["ls-tree", "-r", commit, "keel", "kernel"]), "\n", trim: true),
        [_mode, "blob", sha, path] <- [String.split(line, ~r/\s/, parts: 4)],
        do: {path, sha}

  pick = fn rule -> Enum.filter(files, fn {path, _} -> rule.(path) end) end

  %{
    before: {pick.(before), lock.(commit, "tether"), lock.(commit, "telemetry")},
    boot: pick.(boot)
  }
end

commits =
  git.(["log", "--first-parent", "-n", "#{count + 1}", "--format=%h %s", branch])
  |> String.split("\n", trim: true)
  |> Enum.map(&String.split(&1, " ", parts: 2))

changed =
  commits
  |> Enum.map(fn [commit, subject] -> {commit, subject, inputs.(commit)} end)
  |> Enum.chunk_every(2, 1, :discard)
  |> Enum.map(fn [{commit, subject, now}, {_, _, was}] ->
    {commit, subject, now.before != was.before, now.boot != was.boot}
  end)

for {commit, subject, old, new} <- changed, old or new,
    do: IO.puts("#{commit} #{if old, do: "before", else: "      "} #{if new, do: "now", else: "   "}  #{subject}")

IO.puts("#{length(changed)} commits on #{branch}: #{Enum.count(changed, &elem(&1, 2))} new programs as it was, " <>
  "at most #{Enum.count(changed, &elem(&1, 3))} as it is")
