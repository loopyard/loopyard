defmodule Loopyard.Inference.IntegrationHealthTest do
  use ExUnit.Case, async: true
  alias Loopyard.Inference.IntegrationHealth
  alias Loopyard.Inference.IntegrationHealth.{Tools, Images}

  test "failures are scoped, quiet until recovery, and independent of command status" do
    item = %{name: "mcp__loopyard__confirm", status: :error, output: ""}
    empty = MapSet.new()
    observe = fn down, item -> IntegrationHealth.observe([Tools, Images], down, item) end
    assert {^empty, []} = observe.(empty, %{item | output: "Declined"})
    assert {^empty, []} = observe.(empty, %{item | name: "Bash"})
    assert {down, [{Tools, {:error, _}}]} = observe.(empty, item)
    assert {^down, []} = observe.(down, %{item | output: "Transport closed"})
    assert {^down, []} = observe.(down, %{item | name: "Bash", status: :ok})
    assert {^empty, [{Tools, :recovered}]} = observe.(down, %{item | status: :ok})
    assert {^down, [{Tools, {:error, _}}]} = observe.(empty, item)
  end

  test "a connected helper can return an empty failure without losing its transport" do
    step = %{name: "mcp__loopyard__confirm", status: :error, output: "", tools_connected: true}

    assert :skip = Tools.observe(step)
    assert {:error, _} = Tools.observe(%{step | output: "Transport closed"})
    assert {:error, _} = Tools.observe(%{step | tools_connected: nil})
    assert {:error, _} = Tools.observe(%{kind: :tools_connection, connected: false})
  end

  defmodule Broken do
    def observe(_), do: raise("bad provider")
  end

  test "a broken observer does not prevent the others from checking a step" do
    item = %{integration: :image, status: :error}
    {down, events} = IntegrationHealth.observe([Broken, Images], MapSet.new(), item)
    assert length(events) == 2
    assert down == MapSet.new([Broken, Images])
  end

  test "image delivery requires a stored artifact even if the tool reported success" do
    item = %{status: :ok, images: []}
    assert :skip = Images.observe(item)
    item = Map.put(item, :integration, :image)
    assert {:error, _} = Images.observe(item)
    assert :ok = Images.observe(%{item | images: [%{sha: "stored"}]})
  end
end
