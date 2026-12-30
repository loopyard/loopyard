defmodule Loopyard.AgentSettings.Shell do
  @moduledoc """
  Reads a shell command the way a shell would, as far as it can be sure, and
  says whether it only reads and measures.

  The deciding is done here, on the mothership, and not in a coding agent's
  own rule language: Claude Code's prefix rules (`Bash(ls:*)`) still ask for
  `ls` outside the project, and cannot say "find, but not -delete" or "git
  log, but not --output". Codex has no rules it takes at launch.

  It is deliberately small and refuses anything it cannot read for certain.
  A command is read only when it parses into simple commands joined by `;`,
  `&&`, `||` or `|`, made only of literal words (quotes allowed), and every
  one of them is a command known to only read, with arguments that keep it
  so. Any of these makes it "not known", and the person is asked as before:

    * `$`, backticks, `(`, `)`, `{`, `}`: expansion, substitution, subshells
    * `<`, here-documents, and any `>` other than to /dev/null or `2>&1`
    * a lone `&`, `|&`, `#`, `!`, a newline, a control character
    * a leading `NAME=value` (an environment change for one command)
    * a command given as a path, or a word not in the list

  Globs (`*`, `?`, `[`) are allowed only for commands that have no option
  that writes or runs something, because a file named `-delete` would come
  back from the glob as an option.
  """

  # No option of these writes a file or runs another program, so any
  # arguments, globs included, keep them reading.
  @any_args_globs ~w(ls du df stat wc cat head tail grep egrep fgrep md5 shasum sha1sum
                     sha256sum md5sum cksum nl basename dirname realpath readlink)

  # Read only whatever they are given, but without globs.
  @any_args ~w(pwd uname sw_vers whoami id ps pgrep uptime which whereis echo true false
               cd nproc vm_stat lsof diff cmp cut tr column comm jq system_profiler ioreg
               mdfind type w who locale getconf)

  @type segment :: %{words: [String.t()], glob: boolean}

  @doc """
  The simple commands in `command`, in order, or `:unknown` when it holds
  anything this reader is not sure of.
  """
  @spec parse(String.t()) :: {:ok, [segment]} | :unknown
  def parse(command) when is_binary(command) do
    # Space around the whole command is nothing (agents often end one with a
    # newline); a newline inside it starts another command.
    command = String.trim(command)

    if String.valid?(command) and not Regex.match?(~r/[\x00-\x08\x0a-\x1f\x7f]/u, command) do
      command
      |> String.graphemes()
      |> lex(%{word: nil, glob: false, words: [], segs: [], seg_glob: false})
      |> case do
        {:ok, []} -> :unknown
        other -> other
      end
    else
      :unknown
    end
  end

  def parse(_), do: :unknown

  @doc """
  The command to read for a Codex call: Codex shows what it runs as
  `/bin/zsh -lc 'ls -la'`. That form alone is opened up; anything else is
  read as it stands.
  """
  def unwrap(command) do
    with {:ok, [%{words: [shell, flag, inner], glob: false}]} <- parse(command),
         true <- Path.basename(shell) in ~w(sh bash zsh) and flag in ~w(-c -lc) do
      inner
    else
      _ -> command
    end
  end

  @doc "Whether `command` only reads and measures, as far as can be proven."
  def read_only?(command) do
    case parse(unwrap(command)) do
      {:ok, segments} -> Enum.all?(segments, &(read_only_segment?(&1) and not private?(&1)))
      :unknown -> false
    end
  end

  # Reading changes nothing, but what is read goes to the model. A word that
  # names where keys and sign-ins are kept keeps the question, so does asking
  # jq for the environment. This is a net for the plain cases, not a wall: a
  # search across a whole home folder still passes over such files.
  @private ~r/(\.ssh|\.aws|\.gnupg|\.netrc|\.npmrc|\.pgpass|\.docker\/config|\.kube|\.config\/gh|\.loopyard|\.claude\/\.credentials|\.codex\/auth|keychain|id_rsa|id_ed25519|id_ecdsa|\.pem\b|\.p12\b|\.key\b|\.env\b|credential|secret|token|password|passwd|shadow)/i

  @late_option ~r/\bpkill(?:\s+-\S+)*\s+(?:"[^"]*"|'[^']*'|[^\s;|&-]\S*)\s+-[PuUgGtsF]\b/

  @doc """
  Whether `command` has a `pkill` with an option after its pattern. macOS
  reads that option, and what follows it, as more patterns: one digit among
  them matches nearly every process there is.
  """
  def kills_too_much?(command) do
    case parse(unwrap(command)) do
      {:ok, segments} -> Enum.any?(segments, &late_option?/1)
      # Not read for certain: by its look, which may refuse one too many.
      :unknown -> command =~ @late_option
    end
  end

  defp late_option?(%{words: ["pkill" | args]}), do: after_pattern(args)
  defp late_option?(_), do: false

  # Options first, those that take a value with it, then the pattern.
  defp after_pattern([option, _value | rest]) when option in ~w(-P -u -U -g -G -t -s -F),
    do: after_pattern(rest)

  defp after_pattern(["-" <> _ | rest]), do: after_pattern(rest)
  defp after_pattern([_pattern | rest]), do: Enum.any?(rest, &String.starts_with?(&1, "-"))
  defp after_pattern([]), do: false

  @doc "Whether a word names a place where keys and sign-ins are kept."
  def private_word?(word), do: is_binary(word) and word =~ @private

  @doc "Whether a simple command (`parse/1`) reads such a place."
  def private?(%{words: [name | args]}) do
    Enum.any?(args, &(&1 =~ @private)) or
      (name == "jq" and Enum.any?(args, &(&1 =~ ~r/env/i)))
  end

  @doc "Whether one simple command (`parse/1`) only reads."
  def read_only_segment?(%{words: [name | args], glob: glob}) do
    name in @any_args_globs or
      (not glob and allowed?(name, args))
  end

  def read_only_segment?(_), do: false

  # --- reading the command ---

  defp lex([], st), do: finish(st)

  # Separators between simple commands.
  defp lex(["&", "&" | rest], st), do: sep(rest, st)
  defp lex(["|", "|" | rest], st), do: sep(rest, st)
  defp lex(["|", "&" | _], _), do: :unknown
  defp lex(["|" | rest], st), do: sep(rest, st)
  defp lex([";", ";" | _], _), do: :unknown
  defp lex([";" | rest], st), do: sep(rest, st)
  defp lex(["&" | _], _), do: :unknown

  # Output thrown away: `>/dev/null`, `2>/dev/null`, `2>&1`, `>>/dev/null`.
  defp lex([">" | rest], st) do
    fd = st.word

    if fd in [nil, {"1", false}, {"2", false}] do
      rest = if match?([">" | _], rest), do: tl(rest), else: rest

      case rest do
        ["&", d | after_dup] when d in ["1", "2"] ->
          if boundary?(after_dup), do: lex(after_dup, %{st | word: nil}), else: :unknown

        _ ->
          {target, after_target} = rest |> skip_blanks() |> Enum.split_while(&(not blank?(&1)))

          if Enum.join(target) == "/dev/null" and boundary?(after_target),
            do: lex(after_target, %{st | word: nil}),
            else: :unknown
      end
    else
      :unknown
    end
  end

  defp lex([c | rest], st) when c in [" ", "\t"], do: lex(rest, end_word(st))

  defp lex(["'" | rest], st) do
    case Enum.split_while(rest, &(&1 != "'")) do
      {inside, ["'" | after_quote]} -> lex(after_quote, add(st, Enum.join(inside)))
      _ -> :unknown
    end
  end

  defp lex(["\"" | rest], st), do: dquote(rest, [], st)

  defp lex(["\\", c | rest], st), do: lex(rest, add(st, c))
  defp lex(["\\"], _), do: :unknown

  defp lex([c | _], _) when c in ["$", "`", "(", ")", "{", "}", "<", "#", "!"], do: :unknown

  defp lex([c | rest], st) when c in ["*", "?", "["],
    do: lex(rest, %{add(st, c) | glob: true})

  # `NAME=value` before the command: the environment changed for it.
  defp lex([c | rest], st), do: lex(rest, add(st, c))

  defp dquote(["\"" | rest], acc, st),
    do: lex(rest, add(st, acc |> Enum.reverse() |> Enum.join()))

  defp dquote(["\\", c | rest], acc, st) when c in ["\\", "\""],
    do: dquote(rest, [c | acc], st)

  defp dquote([c | _], _, _) when c in ["$", "`", "!", "\\"], do: :unknown
  defp dquote([c | rest], acc, st), do: dquote(rest, [c | acc], st)
  defp dquote([], _, _), do: :unknown

  defp add(%{word: nil} = st, text), do: %{st | word: {text, false}}
  defp add(%{word: {w, g}} = st, text), do: %{st | word: {w <> text, g}}

  defp end_word(%{word: nil} = st), do: st

  defp end_word(%{word: {w, _}} = st),
    do: %{st | words: [w | st.words], word: nil, seg_glob: st.seg_glob or st.glob, glob: false}

  defp sep(rest, st) do
    st = end_word(st)

    case seg(st) do
      {:ok, s} -> lex(rest, %{st | words: [], segs: [s | st.segs], seg_glob: false})
      :unknown -> :unknown
    end
  end

  defp finish(st) do
    st = end_word(st)

    case seg(st) do
      {:ok, s} -> {:ok, Enum.reverse([s | st.segs])}
      :unknown -> :unknown
    end
  end

  defp seg(%{words: []}), do: :unknown

  defp seg(%{words: words, seg_glob: glob}) do
    [name | _] = words = Enum.reverse(words)

    # An assignment (`FOO=1 ls`), a path, or an option where the name goes.
    # The shells Codex names by path (`unwrap/1`) are the one exception;
    # no list here holds them, so they are never read only themselves.
    if (name =~ ~r/\A[A-Za-z0-9_.+-]+\z/ and not String.starts_with?(name, "-")) or
         name =~ ~r/\A\/(usr\/)?bin\/(sh|bash|zsh)\z/,
       do: {:ok, %{words: words, glob: glob}},
       else: :unknown
  end

  defp skip_blanks(list), do: Enum.drop_while(list, &blank?/1)
  defp blank?(c), do: c in [" ", "\t"]

  defp boundary?([]), do: true
  defp boundary?([c | _]), do: c in [" ", "\t", ";", "|", "&"]

  # --- what each command may be given ---

  defp allowed?(name, _args) when name in @any_args, do: true

  defp allowed?("hostname", []), do: true

  # `date` sets the clock when given a time; only formats and zones here.
  defp allowed?("date", args), do: Enum.all?(args, &(&1 in ["-u", "-R"] or &1 =~ ~r/\A\+/))

  # `file -C` writes a compiled magic file.
  defp allowed?("file", args),
    do: not Enum.any?(args, &(String.starts_with?(&1, "--c") or &1 =~ ~r/\A-[a-zA-Z]*C/))

  @find_actions ~w(-delete -exec -execdir -ok -okdir -fprint -fprint0 -fprintf -fls)
  defp allowed?("find", args), do: not Enum.any?(args, &(&1 in @find_actions))

  # `--pre` runs a program on every file searched, `--hostname-bin` one more.
  defp allowed?("rg", args),
    do: not Enum.any?(args, &String.starts_with?(&1, ["--pre", "--hostname-bin"]))

  # `-o` writes the output to a file; `--compress-program` runs one. A long
  # option may be cut short (`--outp=x`), so none that begins so is let by.
  defp allowed?("sort", args),
    do:
      not Enum.any?(
        args,
        &(&1 =~ ~r/\A-[a-zA-Z]*[oT]/ or
            String.starts_with?(&1, ~w(--o --t --co)))
      )

  # `tree -o FILE` writes its output there; `-R` with `-H` writes a page
  # into every folder.
  defp allowed?("tree", args), do: not Enum.any?(args, &(&1 =~ ~r/\A-[a-zA-Z]*[oR]/))

  # `sysctl name=value` and `-w` set a value.
  defp allowed?("sysctl", args),
    do: not Enum.any?(args, &(String.contains?(&1, "=") or &1 =~ ~r/\A-[a-zA-Z]*w/))

  defp allowed?("defaults", [sub | _]) when sub in ~w(read read-type domains find), do: true
  defp allowed?("diskutil", [sub | _]) when sub in ~w(list info), do: true

  defp allowed?("git", args), do: git(args)

  defp allowed?(_, _), do: false

  # Options before git's subcommand: only `-C dir` and `--no-pager`. `-c`,
  # `--git-dir`, `--exec-path` and the rest can make any subcommand run
  # something.
  defp git(["-C", _dir | rest]), do: git(rest)
  defp git(["--no-pager" | rest]), do: git(rest)
  defp git(["-P" | rest]), do: git(rest)
  defp git([sub | args]), do: git_safe_args?(args) and git_sub(sub, args)
  defp git([]), do: false

  # Writes the diff to a file, or runs a configured diff program.
  defp git_safe_args?(args),
    do:
      not Enum.any?(
        args,
        &String.starts_with?(&1, ~w(--ou --ext --exe -o -O --op))
      )

  defp git_sub(sub, _)
       when sub in ~w(status log show diff blame shortlog rev-parse ls-files ls-tree describe
                     cat-file merge-base rev-list),
       do: true

  defp git_sub("worktree", ["list" | _]), do: true
  defp git_sub("stash", ["list" | _]), do: true
  defp git_sub("reflog", args), do: args == [] or hd(args) == "show"
  defp git_sub("remote", args), do: Enum.all?(args, &(&1 in ["-v", "--verbose"]))

  # Reading a value or the list, and nothing that would also change one.
  defp git_sub("config", args) do
    {flags, names} = Enum.split_with(args, &String.starts_with?(&1, "-"))

    Enum.any?(flags, &(&1 in ~w(--get --get-all --get-regexp --list -l))) and
      Enum.all?(flags, &(&1 in ~w(--get --get-all --get-regexp --list -l --global --local
                                   --system --show-origin --show-scope --name-only -z --null))) and
      length(names) <= 2
  end

  defp git_sub("tag", []), do: true

  defp git_sub("tag", [flag | patterns]) when flag in ["-l", "--list"],
    do: not Enum.any?(patterns, &String.starts_with?(&1, "-"))

  defp git_sub("tag", _), do: false
  defp git_sub("branch", args), do: git_branch_lists?(args, false)
  defp git_sub(_, _), do: false

  # `git branch NAME` makes a branch and `-d`, `-m`, `-c` delete, move or
  # copy one: only listing flags, and a name only where a flag takes one or
  # after `--list`.
  @branch_flags ~w(-a -r -v -vv --all --remotes --verbose --list -l --show-current --color
                   --no-color --column --no-column -i --ignore-case --omit-empty)
  @branch_takes ~w(--contains --no-contains --merged --no-merged --points-at)

  defp git_branch_lists?([], _), do: true

  defp git_branch_lists?([flag, _value | rest], listing) when flag in @branch_takes,
    do: git_branch_lists?(rest, listing)

  defp git_branch_lists?([flag | rest], _) when flag in ["--list", "-l"],
    do: git_branch_lists?(rest, true)

  defp git_branch_lists?([flag | rest], listing) when flag in @branch_flags,
    do: git_branch_lists?(rest, listing)

  defp git_branch_lists?(["--sort=" <> _ | rest], listing), do: git_branch_lists?(rest, listing)
  defp git_branch_lists?(["--format=" <> _ | rest], listing), do: git_branch_lists?(rest, listing)

  defp git_branch_lists?(["-" <> _ | _], _), do: false
  defp git_branch_lists?([_pattern | rest], true), do: git_branch_lists?(rest, true)
  defp git_branch_lists?(_, false), do: false
end
