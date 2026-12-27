defmodule Loopyard.Kernels do
  @moduledoc """
  What each machine's kernel last said, and the health gate: a
  `Keel.Mothership.Book` with Loopyard's rule and Loopyard's broadcast.

  Per machine (`get/1`): whether its kernel is linked now (`connected`)
  and how (`via`), what it is (`about`: its build, OTP, Elixir...), the
  bundle it runs, how it got there (`state`), the last step it said
  (`step`), and when.

  The health rule: a bundle on trial is good once the runner it runs has
  reached this server on the machine link and said, among its facts, that
  it runs that bundle (`LoopyardRunner.UnderKernel.facts/0`). Asked again
  whenever a machine changes (the machines topic).
  """

  alias Keel.Mothership.Book

  @topic "machines"

  def child_spec(_opts) do
    Book.child_spec(
      name: __MODULE__,
      healthy?: &__MODULE__.healthy?/2,
      on_change: &__MODULE__.changed/2,
      subscribe: &__MODULE__.subscribe/0,
      recheck?: &__MODULE__.recheck?/1
    )
  end

  # Kept by the book for as long as it runs, so they are named, and a
  # deploy's new code is the one called.
  @doc false
  def changed(id, kernel) do
    Loopyard.WireWatch.kernel(id, kernel)
    Loopyard.broadcast(@topic, {:machines, :kernel})
  end

  @doc false
  def subscribe, do: Loopyard.subscribe(@topic)
  @doc false
  def recheck?(message), do: match?({:machines, :changed}, message)

  @doc "Every machine's kernel, as a map from machine id."
  def all, do: Map.new(Book.all(__MODULE__), fn {id, k} -> {id, shape(k)} end)

  @doc "One machine's kernel, or nil."
  def get(id), do: with(%{} = k <- Book.get(__MODULE__, id), do: shape(k))

  @doc "A kernel said hello on connection `pid`, `via` a way (`Keel.Mothership.Book`)."
  def checked_in(id, pid, via, about, running, state),
    do: Book.checked_in(__MODULE__, id, pid, %{via: via}, about, running, state)

  @doc "A kernel said a step."
  def progress(id, event), do: Book.progress(__MODULE__, id, event)

  @doc """
  Close machine `id`'s kernel link from this end, if it has one (the
  machine was removed). Its kernel dials again, its key is no longer
  known, and it is turned away at the gate (`Loopyard.KernelLink`), so
  nothing of a removed machine stays linked even when its runner was not
  attached to be told.
  """
  def close(id) do
    case Book.get(__MODULE__, id) do
      %{connected: true, pid: pid} when is_pid(pid) ->
        Tether.kick(pid)
        :ok

      _ ->
        :ok
    end
  catch
    :exit, _ -> :ok
  end

  defp shape(kernel), do: Map.merge(kernel, %{machine: kernel.id, via: kernel.assigns[:via]})

  @doc false
  def healthy?(id, hash) do
    Loopyard.Machines.attached?(id) and
      match?(%{"kernel" => %{"bundle" => ^hash}}, Loopyard.Machines.facts(id))
  end
end
