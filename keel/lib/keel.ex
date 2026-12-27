defmodule Keel do
  @moduledoc """
  A small boot layer, and a stack of layers on it.

  A **node** runs one program that rarely changes: the **boot layer**, the
  runtime and this library. Everything else it runs is a **stack** of
  **layers**: bundles of code on disk, each named by the hash of its bytes,
  loaded into the boot layer's VM one on another. The boot layer finds the
  stacks, checks them, loads one, watches it prove itself, and goes back to
  the last good one by itself when it does not (`Keel.Stack`). It opens no
  connection, and boots from disk alone.

  One of the layers is the **link** (`Keel.Link`, in `keel/link`): it dials
  a **mothership** (`Keel.Mothership`, in `keel/mothership`), which says
  which stack to run, fetches the layers that are not here, and hands them
  to the boot layer to try. Being a layer, the link is replaced like any
  other; a link that does not work is gone back from by the boot layer,
  which needs no link for that.

      boot layer   Keel.Stack, Keel.Loader, Keel.Store, Keel.State, Keel.Local
      layer 1      a host's link: Keel.Link and its transport
      layer 2...   what the host runs

  Everything that is a host's choice is given as options.

  ## The boot layer's build

  A layer is compiled against the code under it, and its protocols are
  consolidated over it, so it runs only on what it was cut for: the layers
  under it by their hashes, and the boot layer by its build. `build/1`
  names that exactly: the MD5 of every module of the apps given as `exact:`
  (Elixir apps, whose beams are the same wherever the same source is
  built), and the version of the runtime and of every other app the boot
  layer carries or lends (`runtime:`, the runtime's own libraries a layer
  may ask for: they lie beside the boot layer, which never loads them for
  itself).

      iex> carried = Keel.carried(:keel, [:keel])
      iex> Keel.build(carried) == Keel.build(carried)
      true
  """

  @doc """
  What a boot layer carries: its root application `root` and every one it
  needs, as loaded here, with the `exact` ones (named by their modules'
  MD5s) apart from the rest (named by version), and the `runtime` apps it
  lends to layers (by version).
  `%{exact: [{app, [{module, md5}]}], versions: [{app, vsn}], erts: vsn,
  runtime: [app]}`.
  """
  def carried(root, exact, runtime \\ []) do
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
        ) ++ for(app <- runtime, app not in apps, do: {app, lent_version(app)}),
      erts: List.to_string(:erlang.system_info(:version)),
      runtime: runtime
    }
  end

  # Read from its file: loading it would make it one the boot layer has.
  defp lent_version(app) do
    with dir when is_binary(dir) <- Keel.Loader.runtime_dir(app),
         {:ok, [{:application, ^app, spec}]} <-
           :file.consult(String.to_charlist(Path.join(dir, "#{app}.app"))) do
      to_string(spec[:vsn])
    else
      _ -> "missing"
    end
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
  The build of what a boot layer carries (`carried/3`): the first 16 hex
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
  What a node says it is, in its hello and against a layer's needs: its
  boot layer's `build`, the runtime, and the system it runs on. Every
  value a short string.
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

  @doc "The hash that names a stack: a SHA-256 over its layers' hashes, lowest first; `\"none\"` for no layers."
  def stack_id([]), do: "none"

  def stack_id(hashes) when is_list(hashes),
    do: :crypto.hash(:sha256, Enum.join(hashes, "\n")) |> Base.encode16(case: :lower)

  @doc """
  Why a node that is `about` cannot run a layer that `needs` this on the
  stack of layers `below` it (`stack_id/1`), or nil when it can: OTP,
  Elixir, the boot layer's build and the layers under it must be the ones
  it was cut against (its consolidated protocols are exact only then).
  """
  def cannot_run(needs, about, below \\ "none")

  def cannot_run(needs, about, below) when is_map(needs) do
    here = Map.put(about, "on", below)

    Enum.find_value(~w(otp elixir build on), fn key ->
      if needs[key] != here[key], do: unlike(key, needs[key], here[key])
    end)
  end

  def cannot_run(_needs, _about, _below), do: "it says nothing of what it needs"

  defp unlike("build", need, have),
    do: "it was cut for another boot layer (#{need}), and this one is #{have}"

  defp unlike("on", need, have),
    do: "it was cut to stand on #{short(need)}, and under it is #{short(have)}"

  defp unlike(key, need, have),
    do:
      "it was built for #{if key == "otp", do: "OTP", else: "Elixir"} #{need}, and this node has #{have}"

  @doc "The start of a hash, for a line of text."
  def short(nil), do: "nothing"
  def short(hash) when is_binary(hash), do: String.slice(hash, 0, 12)

  @doc "Whether `v` is a layer's or a stack's hash: 64 lowercase hex digits."
  def hash?(v) when is_binary(v) and byte_size(v) == 64, do: v =~ ~r/\A[0-9a-f]{64}\z/
  def hash?(_), do: false

  @doc "The stack this VM runs now (its hash), or nil."
  def running, do: :persistent_term.get({__MODULE__, :running}, nil)

  @doc false
  def put_running(hash), do: :persistent_term.put({__MODULE__, :running}, hash)
end
