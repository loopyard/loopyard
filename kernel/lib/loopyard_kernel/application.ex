defmodule LoopyardKernel.Application do
  @moduledoc """
  Where a kernel starts. Only when told it is one (`boot: true`: the
  launcher gives `-loopyard_kernel boot true` to the commands it starts as
  a kernel, and the kernel's own release sets it); as the runner's or the
  server's dependency it is a library and starts nothing.

  What it becomes depends on the command (`:init.get_plain_arguments/0`,
  as `loopyard` was given it):

    * `runner start …`: the boot layer (`Keel.Stack`), which runs the
      stack and hands its layers the command line
    * `runner acp …`, `runner mcp …`, `runner install-agent …`: the same
      stack's one-shot command, from disk, linking to nothing
      (`Keel.Local`), its exit status the program's. These are started by
      agents and by the runner: their standard output is a stream someone
      reads, so nothing else is written to it
  """
  use Application

  @commands ~w(acp mcp install-agent)

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:loopyard_kernel, :boot) do
        # The packed program is a whole Loopyard: its own runner and server
        # are in its `lib/` and must not be found before the layers'.
        Keel.Loader.confine()

        case argv() do
          ["runner", "start" | args] ->
            [{Keel.Stack, LoopyardKernel.stack_options(args)}]

          ["runner", command | args] when command in @commands ->
            command(command, args)
            []

          # The kernel's own release, started with no command: a kernel on
          # the runner's folder, as `runner start` with no flags.
          [] ->
            [{Keel.Stack, LoopyardKernel.stack_options([])}]

          other ->
            IO.puts(:stderr, "loopyard kernel: not a kernel's command: #{Enum.join(other, " ")}")
            System.halt(2)
        end
      else
        []
      end

    Supervisor.start_link(children, strategy: :one_for_one, name: LoopyardKernel.Supervisor)
  end

  defp argv do
    Application.get_env(:loopyard_kernel, :argv) ||
      Enum.map(:init.get_plain_arguments(), &List.to_string/1)
  end

  # Beside the application's start, never in it: the layers' applications
  # start through the application controller, busy with this one until
  # `start/2` returns.
  defp command(command, args) do
    if command in ~w(acp mcp), do: :logger.remove_handler(:default)

    spawn(fn ->
      Process.group_leader(self(), Process.whereis(:user))
      :io.setopts(:standard_io, encoding: :unicode)
      home = LoopyardKernel.home(args)

      result =
        Keel.Local.run([command | args],
          store: LoopyardKernel.store(home),
          carried: LoopyardKernel.carried(),
          seed: LoopyardKernel.seed(),
          running_env: LoopyardKernel.running_env()
        )

      case result do
        status when is_integer(status) ->
          System.halt(status)

        {:error, text} ->
          IO.puts(:stderr, "loopyard: #{text}")
          System.halt(1)
      end
    end)
  end
end
