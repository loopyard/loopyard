defmodule LoopyardRunner.UnderKernel do
  @moduledoc """
  The runner as a bundle the kernel runs (`LoopyardKernel.Loader`): the
  kernel starts `:loopyard_runner` and calls `enter/1` with what it knows,
  and the runner links to the server as it does when started by hand.

  It opens its own link, `loopyard.wire` (`Loopyard.Wire`), a second
  Tether connection from the same VM with the same key: each protocol is
  its own listener and its own connection in Tether's model, and the
  server knows both as this machine by the key. Whether the runner
  reached the server is the kernel's health check: the server tells the
  kernel `good` once the runner it runs has said hello on the machine link
  with this bundle among its facts (`facts/0`, `Loopyard.KernelLink`).

  What only the runner needs is in its own file beside the kernel's,
  `runner.json`: `{"paths": [...]}`, the folders agents may be started in
  (`--path` when started by hand).
  """

  require Logger

  @doc "Link to the server as the machine the kernel is: `:ok` or `{:error, text}`."
  def enter(%{home: home, key: key, pin: pin, machine: machine, server: server} = context) do
    Application.put_env(:loopyard_runner, :state_dir, home)

    with {:ok, paths} <- paths(home) do
      Logger.info("runner: started by the kernel, bundle #{binary_part(context.bundle, 0, 12)}")
      Application.put_env(:loopyard_runner, :roots, paths)
      LoopyardRunner.CLI.quiet_dials()
      {host, _port} = context.link || context.relay

      LoopyardRunner.attach(
        url: "https://" <> host,
        pin: pin,
        key: key,
        link: context.link,
        relay: context.relay || LoopyardRunner.RelayAt.kept(),
        machine: machine,
        server: server,
        gone: &removed/1
      )
    end
  end

  @doc "What the runner adds to its facts when a kernel runs it: the bundle."
  def facts do
    case LoopyardKernel.running() do
      nil -> %{}
      hash -> %{"kernel" => %{"bundle" => hash}}
    end
  end

  defp paths(home) do
    with {:ok, text} <- File.read(Path.join(home, "runner.json")),
         {:ok, %{"paths" => [_ | _] = paths}} <- JSON.decode(text),
         true <- Enum.all?(paths, &(is_binary(&1) and Path.type(&1) == :absolute)) do
      {:ok, paths}
    else
      _ -> {:error, "#{home}/runner.json does not say which folders agents may use"}
    end
  end

  # An owner removed this machine. Its kernel is turned away too, by the
  # same key: the runner says so and goes on running nothing new.
  defp removed(server), do: Logger.warning("runner: " <> LoopyardRunner.CLI.removed(server))
end
