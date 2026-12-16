defmodule Loopyard.Case do
  @moduledoc """
  For tests that run an agent for real: a machine with a join token, the real
  runner link dialling the test endpoint from inside this VM, and the stand-in
  for Claude (`test/support/fake_claude`). Everything between the two ends is
  the code that runs in production.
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

  setup do
    {:ok, {machine, token}} =
      Machines.create("test-machine-#{System.unique_integer([:positive])}")

    link = [url: url(), token: token, machine: machine.name]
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

  @doc "Make an agent on the test machine, archived when the test ends."
  def agent(ctx, attrs \\ %{}) do
    {:ok, agent} =
      Agents.create(
        Map.merge(
          %{
            "folder" => System.tmp_dir!(),
            "machine_id" => ctx.machine.id,
            "account_id" => ctx.a.id
          },
          attrs
        )
      )

    ExUnit.Callbacks.on_exit(fn -> Agents.archive(agent.id) end)
    agent
  end

  @doc """
  A Hermetic peer's status (`:up`, `:down`, `:replaced`, ...); `:down` for
  one that is not running.
  """
  def link_status(peer) do
    case Hermetic.info(peer) do
      {:ok, %{status: status}} -> status
      {:error, _} -> :down
    end
  end

  @doc "Wait until `fun` is truthy; fail with `what` if it never is."
  def eventually(fun, what \\ "the condition", tries \\ 200) do
    cond do
      value = fun.() -> value
      tries == 0 -> ExUnit.Assertions.flunk("#{what} never became true")
      true -> Process.sleep(25) && eventually(fun, what, tries - 1)
    end
  end

  @doc "The texts Claude has said to an agent so far."
  def said(id), do: for(%{kind: :text, text: text} <- Agents.view(id).items, do: text)

  def phase(id), do: Agents.view(id).status.phase
  def items(id, kind), do: Enum.filter(Agents.view(id).items, &(&1.kind == kind))
end
