defmodule Keel do
  @moduledoc """
  Send Elixir code to a small kernel, boot something bigger on it, and
  tether back.

  A **kernel** is a small, rarely changed program: the runtime, Tether,
  this library and whatever its host adds to prove who it is. It keeps one
  Tether link to a **mothership**, which tells it which **bundle** to run;
  it fetches the bundle in parts, checks it, loads it into its own VM,
  starts it and waits for the mothership to say it is good, going back to
  the last good one by itself when it is not. With the mothership away, it
  runs its last good bundle from disk.

  Three parts, each public:

    * the kernel's side, `Keel.Node` (and `Keel.Local`, which runs a
      bundle's one-shot command from disk without a link);
    * the mothership's side, `Keel.Mothership` (a Tether handler that
      offers a bundle, serves its parts and keeps each kernel's state in a
      `Keel.Mothership.Book`);
    * the bundle builder, `Keel.Bundle` and `mix keel.bundle`.

  They speak `Keel.Contract` over Tether. Everything that is a host's
  choice is given as options: the Tether protocol name, where bundles are
  kept, how each end proves who it is (TLS options and `authenticate:`),
  which apps a bundle starts and its entry, what "good" means, when a
  switch may happen, and who may have code at all.

  ## A kernel's build

  A bundle is compiled against the code the kernel carries, and its
  protocols are consolidated over it, so a bundle runs only on the kernel
  it was cut for. `build/1` names that code exactly: the MD5 of every
  module of the apps given as `exact:` (Elixir apps, whose beams are the
  same wherever the same source is built), and the version of every other
  app the kernel carries and of the runtime. Erlang apps whose beams embed
  the folder they were built in (telemetry's logger calls) are named by
  version, never by MD5.

      iex> carried = Keel.carried(:keel, [:keel])
      iex> Keel.build(carried) == Keel.build(carried)
      true
  """

  @doc """
  What a kernel carries: its root application `root` and every one it
  needs, as loaded here, with the `exact` ones (named by their modules'
  MD5s) apart from the rest (named by version).
  `%{exact: [{app, [{module, md5}]}], versions: [{app, vsn}], erts: vsn}`.
  """
  def carried(root, exact) do
    apps = closure([root], &loaded_spec/1)

    %{
      exact:
        for app <- apps, app in exact do
          {:ok, mods} = :application.get_key(app, :modules)
          {app, Enum.map(mods, &{&1, &1.module_info(:md5)})}
        end,
      versions:
        for(
          app <- apps,
          app not in exact,
          do: {app, to_string(Application.spec(app, :vsn))}
        ),
      erts: List.to_string(:erlang.system_info(:version))
    }
  end

  defp loaded_spec(app) do
    case Application.load(app) do
      result when result == :ok or elem(result, 1) == {:already_loaded, app} ->
        spec = Application.spec(app)
        Keyword.get(spec, :applications, []) ++ Keyword.get(spec, :included_applications, [])

      _ ->
        :missing
    end
  end

  @doc """
  An application and every one it needs, in order, given `needs` (an app
  to the apps its spec names, or `:missing` for one that is not there: an
  optional one, left out on both sides alike).
  """
  def closure(apps, needs), do: closure(apps, needs, [], [])

  defp closure([], _needs, seen, _missing), do: Enum.reverse(seen)

  defp closure([app | rest], needs, seen, missing) do
    cond do
      app in seen or app in missing ->
        closure(rest, needs, seen, missing)

      true ->
        case needs.(app) do
          :missing -> closure(rest, needs, seen, [app | missing])
          more -> closure(more ++ rest, needs, [app | seen], missing)
        end
    end
  end

  @doc """
  The build of what a kernel carries (`carried/2`): the first 16 hex
  digits of a SHA-256 over one sorted line per module and per app.
  """
  def build(%{exact: exact, versions: versions, erts: erts}) do
    lines =
      ["erts " <> erts] ++
        for({app, vsn} <- versions, do: "app #{app} #{vsn}") ++
        for {_app, mods} <- exact, {mod, md5} <- mods do
          "mod #{mod} " <> Base.encode16(md5, case: :lower)
        end

    lines
    |> Enum.sort()
    |> Enum.join("\n")
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc """
  What a kernel says it is, in its hello and against a bundle's needs:
  its `build`, the runtime, and the system it runs on. Every value a short string.
  """
  def about(carried) do
    {family, name} = :os.type()

    %{
      "build" => build(carried),
      "otp" => List.to_string(:erlang.system_info(:otp_release)),
      "erts" => carried.erts,
      "elixir" => System.version(),
      "arch" => List.to_string(:erlang.system_info(:system_architecture)) |> String.slice(0, 64),
      "os" => "#{family}/#{name}"
    }
  end

  @doc """
  Why a kernel that is `about` cannot run a bundle that `needs` this, or
  nil when it can: the contract, OTP, Elixir and the kernel's build must
  be the ones it was cut against (its consolidated protocols are exact
  only then).
  """
  def cannot_run(needs, about) when is_map(needs) do
    here = Map.put(about, "contract", hd(Keel.Contract.versions()))

    Enum.find_value(~w(contract otp elixir build), fn key ->
      if needs[key] != here[key], do: unlike(key, needs[key], here[key])
    end)
  end

  def cannot_run(_needs, _about), do: "it says nothing of what it needs"

  defp unlike("build", need, have),
    do: "it was cut for another kernel (#{need}), and this one is #{have}"

  defp unlike("contract", need, have),
    do: "it speaks contract #{need}, and this kernel speaks #{have}"

  defp unlike(key, need, have),
    do:
      "it was built for #{if key == "otp", do: "OTP", else: "Elixir"} #{need}, and this kernel has #{have}"

  @doc "The bundle this VM runs now (its hash), or nil."
  def running, do: :persistent_term.get({__MODULE__, :running}, nil)

  @doc false
  def put_running(hash), do: :persistent_term.put({__MODULE__, :running}, hash)
end
