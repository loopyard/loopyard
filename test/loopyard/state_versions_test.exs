defmodule Loopyard.StateVersionsTest do
  # Every long-lived process of the running server says its state version,
  # and holds what it says: a shape that changes without one is found here,
  # not by a deploy.
  use Loopyard.Case, async: false

  # The runner's own processes live in its program, and are in this VM only
  # for the tests; the few of its modules the server runs too have a version.
  alias Loopyard.Deploy.Alive
  alias Loopyard.StateVersion

  defp ours?(module) do
    case :application.get_application(module) do
      {:ok, app} -> app in [:loopyard, :aural, :relay]
      _ -> false
    end
  end

  test "each process holds the keys its module declares" do
    # What a deploy never replaces.
    fixed = [Loopyard.Deploy]

    wrong =
      for {module, pids} <- Alive.processes(),
          ours?(module) and module not in fixed,
          pid <- pids,
          text = wrong(module, pid),
          do: text

    assert wrong == []
  end

  defp wrong(module, pid) do
    case StateVersion.of(module) do
      nil ->
        "#{inspect(module)} has no state version"

      declared ->
        state = :sys.get_state(pid)
        # A handler's is what it keeps in another library's process.
        state = if declared.handler, do: state.assigns, else: state

        unless StateVersion.shaped?(declared, state),
          do:
            "#{inspect(module)} says #{inspect(Enum.sort(List.wrap(declared.keys)))} and holds #{inspect(Enum.sort(Map.keys(state || %{})))}"
    end
  catch
    :exit, _ -> nil
  end

  test "a shape goes one map deeper where it says so" do
    declared = %{keys: [:move, :id], inner: %{move: [:to, :stage]}}
    assert StateVersion.shaped?(declared, %{id: 1, move: nil})
    assert StateVersion.shaped?(declared, %{id: 1, move: %{to: 1, stage: 2}})
    refute StateVersion.shaped?(declared, %{id: 1, move: %{to: 1}})
    refute StateVersion.shaped?(declared, %{id: 1, move: %{to: 1, stage: 2, more: 3}})
    refute StateVersion.shaped?(declared, %{id: 1})
  end

  test "a task is no long-lived process: it is not asked for a state, nor for a version" do
    {:ok, pid} = Task.start(fn -> Process.sleep(:infinity) end)
    refute Map.has_key?(Alive.processes(), __MODULE__)
    refute pid in List.flatten(Map.values(Alive.processes()))
    Process.exit(pid, :kill)
  end

  test "each declared conversion is one its code_change/3 has" do
    {:ok, modules} = :application.get_key(:loopyard, :modules)

    for module <- modules, %{converts: [_ | _]} <- [StateVersion.of(module)] do
      assert function_exported?(module, :code_change, 3), inspect(module)
    end
  end
end
