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
      healthy?: &healthy?/2,
      on_change: fn id, kernel ->
        Loopyard.WireWatch.kernel(id, kernel)
        Loopyard.broadcast(@topic, {:machines, :kernel})
      end,
      subscribe: fn -> Loopyard.subscribe(@topic) end,
      recheck?: &match?({:machines, :changed}, &1)
    )
  end

  @doc "Every machine's kernel, as a map from machine id."
  def all, do: Map.new(Book.all(__MODULE__), fn {id, k} -> {id, shape(k)} end)

  @doc "One machine's kernel, or nil."
  def get(id), do: with(%{} = k <- Book.get(__MODULE__, id), do: shape(k))

  @doc "A kernel said hello on connection `pid`, `via` a way (`Keel.Mothership.Book`)."
  def checked_in(id, pid, via, about, running, state),
    do: Book.checked_in(__MODULE__, id, pid, %{via: via}, about, running, state)

  @doc "A kernel said a step."
  def progress(id, event), do: Book.progress(__MODULE__, id, event)

  defp shape(kernel), do: Map.merge(kernel, %{machine: kernel.id, via: kernel.assigns[:via]})

  @doc false
  def healthy?(id, hash) do
    Loopyard.Machines.attached?(id) and
      match?(%{"kernel" => %{"bundle" => ^hash}}, Loopyard.Machines.facts(id))
  end
end
