defmodule Loopyard.Case do
  @moduledoc """
  For tests that run an agent for real: a machine joined with a code and a
  key of its own, the real runner link dialling the test server's machine
  link (Tether over TLS, `Loopyard.RunnerLink`) from inside this VM, and the
  stand-in for Claude (`test/support/fake_claude`). Everything between the
  two ends is the code that runs in production.
  """
  use ExUnit.CaseTemplate

  alias Loopyard.{Accounts, Agents, Machines}

  using do
    quote do
      import Loopyard.Case
      alias Loopyard.{Accounts, Agents, Machines}
    end
  end

  defp url, do: "http://127.0.0.1:#{Application.get_env(:loopyard, :port)}"

  @doc """
  A machine's own key, as `LoopyardRunner.MachineKey` makes one:
  `%{certificate:, key:}`.
  """
  def machine_key do
    identity =
      Tether.Authority.issue(Tether.Authority.new("loopyard machine"), "loopyard machine")

    Map.take(identity, [:certificate, :key])
  end

  @doc "An owner, to allow machines as."
  def owner do
    Enum.find(Loopyard.People.list(), &(&1.name == "Case owner")) ||
      elem(Loopyard.People.create("Case owner", "owner"), 1)
  end

  @doc """
  A machine asking with `code`, `name` and `certificate` as its runner does
  (`Loopyard.Machines.ask/4`), allowed at once by an owner: `{:ok,
  machine}` or `{:error, text}`.
  """
  def join_now(code, name, certificate) do
    case Machines.ask(code, name, certificate) do
      {:ok, %Loopyard.MachineRequest{id: id}} -> Machines.allow(id, owner())
      other -> other
    end
  end

  @doc """
  Join a machine called `name` as its runner does (asking with a line's
  code, then allowed by an owner), and the options its runner link is
  started with.
  """
  def joined(name) do
    key = machine_key()
    {:ok, machine} = join_now(Machines.invite(), name, key.certificate)

    link = [
      url: url(),
      pin: Loopyard.ServerKey.pin(),
      key: key,
      link: {"127.0.0.1", Loopyard.RunnerLink.link_port()},
      machine: machine.name
    ]

    {machine, link}
  end

  setup do
    # What another test's agents listed is not this one's.
    :ets.delete_all_objects(Loopyard.Inference.Listed)
    {machine, link} = joined("test-machine-#{System.unique_integer([:positive])}")
    start_supervised!({LoopyardRunner.Link, link})
    eventually(fn -> Machines.attached?(machine.id) end)
    on_exit(fn -> Machines.remove(machine.id) end)

    {:ok, a} =
      Accounts.add(
        "a-#{System.unique_integer([:positive])}",
        "sk-ant-tok-a-" <> String.duplicate("x", 40)
      )

    {:ok, b} =
      Accounts.add(
        "b-#{System.unique_integer([:positive])}",
        "sk-ant-tok-b-" <> String.duplicate("x", 40)
      )

    {:ok, machine: machine, link: link, a: a, b: b}
  end

  def install_bridge(ctx, script) do
    # Use the real ACP bridge with a stand-in for just the provider.
    fixture = Path.expand(script, __DIR__)
    ebin = Application.app_dir(:loopyard_runner, "ebin")

    bridge = %{
      "command" => System.find_executable("elixir"),
      "args" => [
        "--erl",
        "+S 2:2",
        "-pa",
        ebin,
        "-e",
        ~s|LoopyardRunner.Acp.main(["--", "/bin/sh", hd(System.argv()), "shot.png"])|,
        "--",
        fixture
      ]
    }

    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", bridge))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == bridge end)
  end

  @doc "Make an agent on the test machine, archived when the test ends."
  def agent(ctx, attrs \\ %{}) do
    {:ok, agent} =
      Agents.create(
        Map.merge(
          %{
            "folder" => System.tmp_dir!(),
            "machine_id" => ctx.machine.id,
            "account_id" => ctx.a.id,
            # Tests see what is asked; one made by a person never asks.
            "never_ask" => false
          },
          attrs
        )
      )

    ExUnit.Callbacks.on_exit(fn -> Agents.archive(agent.id) end)
    agent
  end

  @doc """
  A Tether peer's status (`:up`, `:down`, `:replaced`, ...); `:down` for
  one that is not running.
  """
  def link_status(peer) do
    case Tether.info(peer) do
      {:ok, %{status: status}} -> status
      {:error, _} -> :down
    end
  end

  @doc "Wait until `fun` is truthy; fail with `what` if it never is."
  def eventually(fun, what \\ "the condition", tries \\ 200) do
    cond do
      value = fun.() -> value
      tries == 0 -> ExUnit.Assertions.flunk("#{said_of(what)} never became true")
      true -> Process.sleep(25) && eventually(fun, what, tries - 1)
    end
  end

  # What was waited for, or a function that says it and how things stand
  # instead, asked only once it did not come.
  defp said_of(what) when is_function(what, 0), do: what.()
  defp said_of(what), do: what

  @doc """
  `module` loaded again, as a deploy that changed it does; nothing may hold
  the code from before, or that deploy could not be gone back from.
  """
  def taken_again(module) do
    alias Loopyard.Deploy.Switch
    ExUnit.Assertions.assert(Switch.free([module], 5_000) == :ok)
    {^module, beam, file} = :code.get_object_code(module)
    {:module, _} = :code.load_binary(module, file, beam)
    ExUnit.Assertions.assert(Switch.free([module], 8_000) == :ok)
  end

  @doc "The texts Claude has said to an agent so far."
  def said(id), do: for(%{kind: :text, text: text} <- Agents.view(id).items, do: text)

  def phase(id), do: Agents.view(id).status.phase
  def items(id, kind), do: Enum.filter(Agents.view(id).items, &(&1.kind == kind))
end
