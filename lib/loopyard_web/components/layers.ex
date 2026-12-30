defmodule LoopyardWeb.Layers do
  @moduledoc """
  The three layers of Loopyard's own software on a machine, and which one of
  each it runs:

    * the **kernel**, the boot layer (`LoopyardKernel`): it starts the other
      two, and puts back the ones before when new ones do not work;
    * the **link** (`Loopyard.Bundle`'s first layer): how the machine
      reaches this server;
    * the **runner** (its second): what runs the agents.

  None has a version number: each is named by the hash of what it is, so
  two machines that say the same run the same. A machine says its kernel's
  hash and one hash for the two layers over it together, so those two are
  told apart when they are this server's, and said as one when they are not.
  """

  @doc """
  The layers machine `m` runs, lowest first, each `%{id:, name:, for:,
  version:, note:}`, `version` nil when it has not said. `kernel` is
  `Loopyard.Kernels.get/1`'s (or nil), `bundle` this server's
  (`Loopyard.Bundle.current/0`), `server` what this Loopyard is called.
  """
  def of(m, kernel, bundle, server) do
    facts = (m.attached && m.facts["kernel"]) || %{}
    about = (kernel && kernel.about) || facts
    {link, runner, note} = over(facts["bundle"] || (kernel && kernel.running), bundle, m)

    [
      %{
        id: "kernel",
        name: "Kernel",
        for: "Starts the other two, and goes back when a new one does not work",
        version: short(about["build"]),
        note: is_binary(about["otp"]) && "Erlang #{about["otp"]}"
      },
      %{
        id: "link",
        name: "Link",
        for: "How it reaches #{server}",
        version: link,
        note: nil
      },
      %{id: "runner", name: "Runner", for: "Runs the agents", version: runner, note: note}
    ]
  end

  @doc "The layers in one line, for a row that leads to them; nil when none is known."
  def line(layers) do
    case for(%{version: v} = l when is_binary(v) <- layers, do: "#{l.name} #{v}") do
      [] -> nil
      said -> Enum.join(said, " · ")
    end
  end

  # This server's own stack: each layer by its own hash.
  defp over(hash, %{hash: hash, layers: [link, runner]}, _m) when is_binary(hash),
    do: {short(link.hash), short(runner.hash), nil}

  # Another: the one name it has for both.
  defp over(hash, _bundle, _m) when is_binary(hash),
    do: {nil, short(hash), "With its link"}

  # No kernel under it: the whole program is the runner, by its build's name.
  defp over(_hash, _bundle, %{attached: true, facts: %{"build" => build}}) when is_binary(build),
    do: {nil, build |> String.split("-") |> List.last(), "One program"}

  defp over(_hash, _bundle, _m), do: {nil, nil, nil}

  defp short(hash) when is_binary(hash), do: String.slice(hash, 0, 8)
  defp short(_), do: nil
end
