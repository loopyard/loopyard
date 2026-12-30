defmodule Loopyard.AgentSettings do
  @moduledoc """
  One set of settings per kind of coding agent (Claude Code, Codex), kept on
  the mothership and given to every agent of that kind on every machine. No
  file on a machine is written or read for them.

  Kept in the owner's settings (`Loopyard.Settings`, key `agent_settings`),
  one entry per kind:

      %{"never_ask" => [rule], "always_ask" => [rule], "refuse" => [rule],
        "pass" => %{...}}

  A rule is one of:

    * `%{"reading" => true}`: reading and measuring (`Loopyard.AgentSettings.Shell`),
      and the agent's own Read, Grep, Glob and LS tools, anywhere on the machine
    * `%{"tool" => "Bash", "command" => "mix test"}`: a command starting with
      those words, whatever follows
    * `%{"tool" => "WebFetch"}`: every use of one tool

  `pass` is handed to that kind as it is (Claude Code's settings, Codex's
  config) for what only it understands.

  Where each part is decided:

    * never ask: here, when the agent's request for permission arrives
      (`decide/3`, from `Loopyard.Agents.Server`). Both kinds send every
      request through the mothership, so it holds for agents already
      running, and the shell is read by one small parser that can be
      tested, instead of each agent's own rule language.
    * always ask, refuse: here too, and also given to Claude Code at launch
      as its own `ask` and `deny` rules (`claude_settings/1`), so they win
      over a machine's own settings file, which could otherwise allow a
      command without asking anyone.
  """

  alias Loopyard.AgentSettings.Shell
  alias Loopyard.Settings

  @key "agent_settings"
  @lists ~w(never_ask always_ask refuse)
  @reading %{"reading" => true}
  # Tools that only read, wherever they point.
  @reading_tools ~w(Read Grep Glob LS)

  # A rule is only offered for a command whose own words say what it does:
  # never for a program that runs whatever it is given.
  @runs_anything ~w(sh bash zsh fish dash ksh csh tcsh sudo su doas env xargs nohup time
                    timeout nice exec eval command builtin python python2 python3 ruby node
                    deno bun perl php lua osascript npx bunx pnpx open ssh)
  # Nor for a program that deletes, moves, sends or rewrites what it is
  # given: what follows its name is a path or an address, not what it does.
  @takes_paths ~w(rm rmdir mv cp ln dd chmod chown chflags kill killall pkill curl wget nc
                  scp sftp rsync find sed awk tee truncate shred mkfs srm unlink install)
  # And these only with what they are asked to do: "git …" alone would be
  # every push.
  @not_alone ~w(git launchctl security defaults diskutil make docker kubectl brew npm)

  def lists, do: @lists
  def reading, do: @reading

  defp default,
    do: %{"never_ask" => [@reading], "always_ask" => [], "refuse" => [], "pass" => %{}}

  defp all, do: Settings.get(@key) || %{}

  def subscribe, do: Loopyard.subscribe(@key)

  @doc "The settings for agents of `kind`, the shipped default until changed."
  def get(kind) when is_binary(kind) do
    case all()[kind] do
      %{} = stored -> Map.merge(default(), stored)
      _ -> default()
    end
  end

  defp put(kind, entry) do
    Settings.put(@key, Map.put(all(), kind, entry))
    Loopyard.broadcast(@key, {:agent_settings, kind})
    :ok
  end

  @doc "Add `rule` to one of the lists of `kind`, once."
  def add(kind, list, rule) when list in @lists do
    with {:ok, rule} <- valid(rule) do
      entry = get(kind)
      rules = entry[list]

      if rule in rules,
        do: :ok,
        else: put(kind, Map.put(entry, list, rules ++ [rule]))
    end
  end

  @doc "Take `rule` out of one of the lists of `kind`."
  def remove(kind, list, rule) when list in @lists do
    entry = get(kind)
    put(kind, Map.put(entry, list, List.delete(entry[list], rule)))
  end

  @doc "A rule as it is kept, or `:error` for anything else."
  def valid(%{"reading" => true}), do: {:ok, @reading}

  def valid(%{"tool" => "Bash", "command" => command}) when is_binary(command) do
    words = String.split(command)

    if words != [] and Enum.all?(words, &(&1 =~ ~r/\A[A-Za-z0-9._\/@:=+,-]+\z/)) and
         not String.starts_with?(hd(words), "-"),
       do: {:ok, %{"tool" => "Bash", "command" => Enum.join(words, " ")}},
       else: :error
  end

  def valid(%{"tool" => tool} = rule) when is_binary(tool) and map_size(rule) == 1 do
    if tool =~ ~r/\A[A-Za-z0-9_.:\- ]{1,80}\z/ and tool != "Bash",
      do: {:ok, %{"tool" => tool}},
      else: :error
  end

  def valid(_), do: :error

  @doc """
  What the settings say about a request for permission from an agent of
  `kind`: `:allow` (never ask), `:refuse`, or `:ask` the person. With
  `never_ask?`, the agent's own setting, what no rule here speaks of is
  allowed; what is refused or always asked still is.
  """
  def decide(kind, tool, input, never_ask? \\ false) do
    entry = get(kind)
    command = if tool == "Bash", do: command(input)

    cond do
      tool == "Bash" and not is_binary(command) -> :ask
      matches?(entry["refuse"], tool, command) -> :refuse
      tool == "Bash" and Shell.kills_too_much?(command) -> :refuse
      matches?(entry["always_ask"], tool, command) -> :ask
      never_ask? -> :allow
      never_ask?(entry["never_ask"], tool, command || input) -> :allow
      true -> :ask
    end
  end

  defp command(%{"command" => c}) when is_binary(c), do: c
  defp command(_), do: nil

  # Any part of the command matching a rule.
  defp matches?(rules, "Bash", command) do
    case Shell.parse(Shell.unwrap(command)) do
      {:ok, segments} -> Enum.any?(segments, fn s -> Enum.any?(rules, &covers?(&1, s)) end)
      # Unreadable: whether a part of it is a refused command cannot be
      # told here; it is asked, and Claude Code applies its own copy.
      :unknown -> false
    end
  end

  defp matches?(rules, tool, _), do: %{"tool" => tool} in rules

  # Every part of the command allowed, by reading or by a rule.
  defp never_ask?(rules, "Bash", command) do
    reading? = @reading in rules

    case Shell.parse(Shell.unwrap(command)) do
      {:ok, segments} ->
        Enum.all?(segments, fn s ->
          (reading? and Shell.read_only_segment?(s) and not Shell.private?(s)) or
            Enum.any?(rules, &covers?(&1, s))
        end)

      :unknown ->
        false
    end
  end

  defp never_ask?(rules, tool, input),
    do:
      (@reading in rules and tool in @reading_tools and not private?(input)) or
        %{"tool" => tool} in rules

  # What a reading tool is pointed at: a file, a folder, a pattern of names.
  defp private?(input),
    do: Enum.any?(~w(file_path path glob), &Shell.private_word?(is_map(input) && input[&1]))

  defp covers?(%{"tool" => "Bash", "command" => prefix}, %{words: words}),
    do: List.starts_with?(words, String.split(prefix))

  defp covers?(_, _), do: false

  @doc """
  The rule "Always allow" would keep for this request, or nil when there is
  none it can safely make: a command it cannot read, one that runs whatever
  it is given, a file edit.
  """
  def suggest("Bash", input) do
    with c when is_binary(c) <- command(input),
         {:ok, segments} <- Shell.parse(Shell.unwrap(c)),
         [_ | _] = asking <- Enum.reject(segments, &Shell.read_only_segment?/1),
         [shape] <- asking |> Enum.map(&shape/1) |> Enum.uniq(),
         true <- is_binary(shape) do
      %{"tool" => "Bash", "command" => shape}
    else
      _ -> nil
    end
  end

  def suggest(tool, _input)
      when tool in ~w(Edit Write MultiEdit NotebookEdit SendMessage AskUserQuestion),
      do: nil

  def suggest(tool, _input) when is_binary(tool) do
    case valid(%{"tool" => tool}) do
      {:ok, rule} -> rule
      :error -> nil
    end
  end

  def suggest(_, _), do: nil

  # The program and what it is asked to do: `mix test`, `npm run build`,
  # `git push`. Never a path, an option or a value.
  defp shape(%{words: [name | rest]}) do
    sub = Enum.take_while(rest, &(&1 =~ ~r/\A[a-z][a-z0-9_-]*(:[a-z0-9_-]+)*\z/))

    sub =
      if name in ~w(npm pnpm yarn bundle uv poetry),
        do: Enum.take(sub, 2),
        else: Enum.take(sub, 1)

    words = [name | sub]

    cond do
      Path.basename(name) in @runs_anything ->
        nil

      name in @takes_paths ->
        nil

      sub == [] and name in @not_alone ->
        nil

      true ->
        with(
          {:ok, r} <- valid(%{"tool" => "Bash", "command" => Enum.join(words, " ")}),
          do: r["command"],
          else: (_ -> nil)
        )
    end
  end

  @doc "A rule in a few words, as a list or a card shows it."
  def describe(%{"reading" => true}), do: "Reading and measuring"
  def describe(%{"tool" => "Bash", "command" => c}), do: c <> " …"
  def describe(%{"tool" => tool}), do: tool
  def describe(_), do: "?"

  @doc """
  What Claude Code is given with `--settings`: the record's `pass`, with
  its always-ask and refused rules as Claude Code's own `ask` and `deny`
  rules, and `base`'s permissions (Loopyard's own ask for SendMessage)
  kept whatever `pass` says.
  """
  def claude_settings(base) do
    entry = get("claude")
    pass = if is_map(entry["pass"]), do: entry["pass"], else: %{}
    perms = if is_map(pass["permissions"]), do: pass["permissions"], else: %{}
    base_perms = base["permissions"] || %{}

    lists = fn key, extra ->
      Enum.uniq(List.wrap(base_perms[key]) ++ List.wrap(perms[key]) ++ extra)
    end

    permissions =
      perms
      |> Map.merge(base_perms)
      |> Map.put("ask", lists.("ask", claude_rules(entry["always_ask"])))
      |> Map.put("deny", lists.("deny", claude_rules(entry["refuse"])))
      |> Map.reject(fn {_, v} -> v == [] end)

    pass |> Map.merge(Map.drop(base, ["permissions"])) |> Map.put("permissions", permissions)
  end

  # Claude Code's rule for each: `Bash(mix test:*)` is "mix test" with
  # anything after it (checked with CLI 2.1.346: an ask rule given this way
  # asks even when the machine's own settings allow the command).
  defp claude_rules(rules) do
    for rule <- rules, r = claude_rule(rule), do: r
  end

  defp claude_rule(%{"tool" => "Bash", "command" => c}), do: "Bash(#{c}:*)"
  defp claude_rule(%{"tool" => tool}), do: tool
  defp claude_rule(_), do: nil

  @doc """
  What Codex is given as its config at launch (`CODEX_CONFIG`, which
  codex-acp merges into the session's config): the record's `pass`. Codex
  takes no command rules this way; never ask, always ask and refuse are
  applied here when Codex asks.
  """
  def codex_config do
    case get("codex")["pass"] do
      %{} = pass -> pass
      _ -> %{}
    end
  end
end
