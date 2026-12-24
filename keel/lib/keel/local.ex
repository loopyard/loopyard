defmodule Keel.Local do
  @moduledoc """
  A stack's one-shot command, run from disk in a VM of its own, linking to
  nothing: what a node's VM starts as a child process (a tool, a bridge)
  runs the same stack as the node that started it.

      Keel.Local.run(["status"],
        store: "/var/lib/thing/keel",
        carried: Keel.carried(:thing_boot, [:keel, :thing_boot]),
        seed: ["/opt/thing/priv/1-link.layer", "/opt/thing/priv/2-thing.layer"],
        running_env: "THING_STACK")

  Which stack: the one named by `running_env:` (the one the node that
  started this process runs, `Keel.Stack`), then the ledger's good one, its
  previous and older, and last the one shipped with the program. Each layer
  is checked as the node checks it, and must be cut for this boot layer.
  A stack that would first have to migrate state (`Keel.State`) is passed
  over: only the node does that. The layers' applications start, no layer
  is entered, and the highest one's `run/1` is called with the arguments;
  what it returns (an exit status) is returned.

  Nothing is written but the shipped stack, unpacked the first time it is
  needed. Nothing is logged: a command's standard output is often a stream
  someone else reads.
  """

  alias Keel.{Loader, State, Store}

  @doc """
  Run the entry's `run(args)` from the stack chosen as above: its return
  (an integer exit status), or `{:error, text}` when no stack can.
  """
  def run(args, opts) do
    store = Keyword.fetch!(opts, :store)
    lent = Keyword.fetch!(opts, :carried).runtime

    with {:ok, id, layers} <- choose(opts),
         :ok <- mount(store, layers, lent),
         {_hash, top} = List.last(layers),
         mod when mod != nil <- Loader.entry(top) || {:error, "it has no entry"},
         true <- function_exported?(mod, :run, 1) || {:error, "its entry has no run/1"} do
      Keel.put_running(id)
      mod.run(args)
    end
  end

  defp mount(store, layers, lent) do
    Enum.find_value(layers, :ok, fn {hash, manifest} ->
      case Loader.mount(Store.dir(store, hash), manifest, %{}, enter: false, runtime: lent) do
        :ok -> nil
        error -> error
      end
    end)
  end

  @doc """
  The stack a command runs, without loading it: `{:ok, id, [{hash,
  manifest}]}`, lowest first, or `{:error, text}`.
  """
  def choose(opts) do
    store = Keyword.fetch!(opts, :store)
    about = Keel.about(Keyword.fetch!(opts, :carried))
    st = if Store.usable(store) == :ok, do: Store.state(store), else: Store.none()
    named = (env = opts[:running_env]) && System.get_env(env)

    [named, st["good"], st["previous"], st["older"]]
    |> Enum.filter(&Keel.hash?/1)
    |> Enum.uniq()
    |> Enum.find_value(&try(store, &1, st, about)) ||
      seed(store, opts[:seed] || [], st, about) ||
      {:error, "there is no stack here this program can run"}
  end

  defp try(store, id, st, about) do
    with %{"layers" => [_ | _] = hashes} <- st["stacks"][id],
         ^id <- Keel.stack_id(hashes),
         [_ | _] = layers <- check(store, hashes, st, about, []) do
      {:ok, id, layers}
    else
      _ -> nil
    end
  end

  defp check(_store, [], _st, _about, checked), do: Enum.reverse(checked)

  defp check(store, [hash | rest], st, about, checked) do
    on = Keel.stack_id(checked |> Enum.reverse() |> Enum.map(&elem(&1, 0)))

    with mhash when is_binary(mhash) <- st["manifests"][hash],
         {:ok, manifest} <- Store.verify(store, hash, mhash),
         nil <- Keel.cannot_run(manifest["needs"], about, on),
         :nothing <- State.needs(manifest["state"], st["state"]) do
      check(store, rest, st, about, [{hash, manifest} | checked])
    else
      _ -> nil
    end
  end

  defp seed(_store, [], _st, _about), do: nil

  defp seed(store, files, st, about) do
    with :ok <- Store.usable(store),
         [_ | _] = taken <- seeded(store, files) do
      hashes = Enum.map(taken, &elem(&1, 0))
      id = Keel.stack_id(hashes)

      st = %{
        st
        | "stacks" => %{id => %{"layers" => hashes}},
          "manifests" => Map.new(taken)
      }

      try(store, id, st, about)
    else
      _ -> nil
    end
  end

  defp seeded(store, files) do
    Enum.reduce_while(files, [], fn file, taken ->
      case Store.seed(store, file) do
        {:ok, hash, mhash} -> {:cont, taken ++ [{hash, mhash}]}
        _ -> {:halt, nil}
      end
    end)
  end
end
