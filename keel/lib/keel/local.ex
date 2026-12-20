defmodule Keel.Local do
  @moduledoc """
  A bundle's one-shot command, run from disk in a VM of its own, linking
  to nothing: what a kernel's VM starts as a child process (a tool, a
  bridge) runs the same bundle as the kernel that started it.

      Keel.Local.run(["status"],
        store: "/var/lib/thing/keel",
        carried: Keel.carried(:thing_kernel, [:keel, :thing_kernel, :tether]),
        seed: "/opt/thing/priv/first.bundle",
        running_env: "THING_BUNDLE")

  Which bundle: the one named by `running_env:` (the hash the kernel that
  started this process runs, `Keel.Node`), then the store's good one, its
  previous, and last the one shipped with the kernel. Each is checked
  against its manifest and the manifest against the store's state before
  it loads, as the kernel checks it, and must be cut for this kernel. Its
  applications start, and the entry's `run/1` is called with the
  arguments; what it returns (an exit status) is returned.

  Nothing is written but the shipped bundle, unpacked the first time it is
  needed. Nothing is logged: a command's standard output is often a
  stream someone else reads.
  """

  alias Keel.{Loader, Store}

  @doc """
  Run the entry's `run(args)` from the bundle chosen as above: its return
  (an integer exit status), or `{:error, text}` when no bundle can.
  """
  def run(args, opts) do
    with {:ok, hash, dir, manifest} <- choose(opts),
         :ok <- Loader.mount(dir, manifest, %{}, enter: false),
         mod when mod != nil <- Loader.entry(manifest) || {:error, "it has no entry"},
         true <- function_exported?(mod, :run, 1) || {:error, "its entry has no run/1"} do
      Keel.put_running(hash)
      mod.run(args)
    end
  end

  @doc """
  The bundle a command runs, without loading it:
  `{:ok, hash, dir, manifest}` or `{:error, text}`.
  """
  def choose(opts) do
    store = Keyword.fetch!(opts, :store)
    about = Keel.about(Keyword.fetch!(opts, :carried))

    st =
      case Store.usable(store) do
        :ok -> Store.state(store)
        _ -> %{"good" => nil, "previous" => nil, "manifests" => %{}}
      end

    named = (env = opts[:running_env]) && System.get_env(env)

    candidates =
      Enum.uniq(Enum.filter([named, st["good"], st["previous"]], &Keel.Contract.hash?/1))

    Enum.find_value(candidates, fn hash -> try(store, hash, st["manifests"][hash], about) end) ||
      seed(store, opts[:seed], about) ||
      {:error, "there is no bundle here this kernel can run"}
  end

  defp try(store, hash, mhash, about) when is_binary(mhash) do
    with {:ok, manifest} <- Store.verify(store, hash, mhash),
         nil <- Keel.cannot_run(manifest["needs"], about) do
      {:ok, hash, Store.dir(store, hash), manifest}
    else
      _ -> nil
    end
  end

  defp try(_store, _hash, _mhash, _about), do: nil

  defp seed(_store, nil, _about), do: nil

  defp seed(store, file, about) do
    with :ok <- Store.usable(store),
         {:ok, hash, mhash} <- Store.seed(store, file) do
      try(store, hash, mhash, about)
    else
      _ -> nil
    end
  end
end
