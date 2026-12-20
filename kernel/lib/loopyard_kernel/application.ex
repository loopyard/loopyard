defmodule LoopyardKernel.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # A kernel only in its own release (`boot: true`); as the runner's or
    # the server's dependency it is a library and starts nothing.
    children =
      if Application.get_env(:loopyard_kernel, :boot), do: [LoopyardKernel.Link], else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: LoopyardKernel.Supervisor)
  end
end
