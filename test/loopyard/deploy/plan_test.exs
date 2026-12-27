defmodule Loopyard.Deploy.PlanTest do
  # Which way a deploy goes: every kind of change that must restart the
  # server is caught, and says so.
  use ExUnit.Case, async: true

  alias Loopyard.Deploy.Plan

  @held "Elixir.Loopyard.Held1"

  defp manifest(changes \\ []) do
    base = %{
      "runtime" => %{"erts" => "17", "elixir" => "1.20", "launcher" => "a", "crypto" => "5 x"},
      "deps" => %{"jason" => "1.4.4 aa", "bandit" => "1.12.5 bb"},
      "config" => %{"loopyard" => "c"},
      "ours" => %{
        "loopyard" => %{
          "spec" => "s",
          "modules" => %{
            @held => %{
              "code" => "1",
              "starts" => "i",
              "roles" => ["GenServer"],
              "state" => %{"version" => 1, "keys" => ["a"], "converts" => [], "handler" => false}
            },
            "Elixir.Loopyard.Plain" => %{"code" => "1"},
            "Elixir.Loopyard.Shape" => %{"code" => "1", "struct" => ["a"]},
            "Elixir.Loopyard.Deploy" => %{"code" => "1"},
            "Elixir.Loopyard.Application" => %{"code" => "1", "roles" => ["Application"]},
            "Elixir.Loopyard.Socket" => %{
              "code" => "1",
              "roles" => ["Tether.Handler"],
              "state" => %{"version" => 1, "keys" => ["a"], "converts" => [], "handler" => true}
            },
            "Elixir.Loopyard.Bare" => %{"code" => "1", "roles" => ["GenServer"]}
          }
        },
        "keel" => %{"spec" => "s", "modules" => %{"Elixir.Keel.Frames" => %{"code" => "1"}}}
      },
      "protocols" => %{"Elixir.Jason.Encoder" => "p"},
      "tree" => [["Loopyard.Store", "x"], ["Loopyard.Updates", "y"]],
      "format" => 3
    }

    Enum.reduce(changes, base, fn {path, value}, all ->
      if value == :gone, do: elem(pop_in(all, path), 1), else: put_in(all, path, value)
    end)
  end

  defp mod(name, key), do: ["ours", "loopyard", "modules", "Elixir.Loopyard." <> name, key]

  defp alive(more \\ %{}) do
    Map.merge(
      %{
        running: [@held, "Elixir.Loopyard.Bare"],
        holding: fn _ -> %{} end,
        touched: fn _ -> %{bytes: 0, kept_by: []} end
      },
      more
    )
  end

  defp plan(changes, alive \\ alive()), do: Plan.of(manifest(), manifest(changes), alive)

  defp restart(changes, alive \\ alive()) do
    assert {:restart, reasons} = plan(changes, alive)
    Enum.join(reasons, "; ")
  end

  test "the same build, a page, a context module, a callback: hot" do
    assert {:hot, %{changed: [], added: [], removed: [], convert: [], migrate: false}} = plan([])

    assert {:hot, %{changed: ["Elixir.Loopyard.Held1", "Elixir.Loopyard.Plain"]}} =
             plan([{mod("Plain", "code"), "2"}, {mod("Held1", "code"), "2"}])
  end

  test "a module added, one removed, a protocol's implementations: hot" do
    new = ["ours", "loopyard", "modules", "Elixir.Loopyard.New"]
    gone = ["ours", "loopyard", "modules", "Elixir.Loopyard.Plain"]

    assert {:hot, plan} =
             plan([
               {new, %{"code" => "1"}},
               {gone, :gone},
               {["protocols", "Elixir.Jason.Encoder"], "q"}
             ])

    assert %{added: ["Elixir.Loopyard.New"], removed: ["Elixir.Loopyard.Plain"]} = plan
    assert plan.protocols == ["Elixir.Jason.Encoder"]
  end

  describe "restarts" do
    test "Erlang, Elixir, the launcher, Erlang's own libraries" do
      assert restart([{["runtime", "erts"], "18"}]) =~ "Erlang changed"
      assert restart([{["runtime", "elixir"], "1.21"}]) =~ "Elixir changed"
      assert restart([{["runtime", "launcher"], "b"}]) =~ "how the program is started changed"
      assert restart([{["runtime", "crypto"], "6 x"}]) =~ "Erlang's crypto changed"
    end

    test "a dependency: another version, other code, new, gone" do
      assert restart([{["deps", "jason"], "1.5.0 cc"}]) =~ "jason changed (1.4.4 to 1.5.0)"
      assert restart([{["deps", "jason"], "1.4.4 cc"}]) =~ "jason changed"
      assert restart([{["deps", "req"], "0.5 aa"}]) =~ "req is new"
      assert restart([{["deps", "jason"], :gone}]) =~ "jason is gone"
    end

    test "settings, applications" do
      assert restart([{["config", "loopyard"], "d"}]) =~ "settings of loopyard"
      assert restart([{["ours", "loopyard", "spec"], "t"}]) =~ "how loopyard is declared"
      assert restart([{["ours", "aural"], %{"spec" => "s", "modules" => %{}}}]) =~ "aural is new"
    end

    test "what the server runs: a part more, one less, another order, started differently" do
      [a, b] = manifest()["tree"]
      assert restart([{["tree"], [a, b, ["New", "z"]]}]) =~ "now also runs New"
      assert restart([{["tree"], [a]}]) =~ "no longer runs Loopyard.Updates"
      assert restart([{["tree"], [b, a]}]) =~ "the order"
      assert restart([{["tree"], [a, ["Loopyard.Updates", "z"]]}]) =~ "runs Loopyard.Updates cha"
    end

    test "what judges a deploy, what starts the server, the machine core" do
      assert restart([{mod("Deploy", "code"), "2"}]) =~ "Loopyard.Deploy changed"
      assert restart([{mod("Application", "code"), "2"}]) =~ "Loopyard.Application changed"

      assert restart([{["ours", "keel", "modules", "Elixir.Keel.Frames", "code"], "2"}]) =~
               "Keel.Frames changed"
    end

    test "native code" do
      new = ["ours", "loopyard", "modules", "Elixir.Loopyard.Nif"]
      assert restart([{new, %{"code" => "1", "on_load" => true}}]) =~ "loads native code"
    end

    test "a process with no state version; one whose module is gone" do
      assert restart([{mod("Bare", "code"), "2"}]) =~ "Bare runs now and has no state version"

      assert restart([{["ours", "loopyard", "modules", @held], :gone}]) =~
               "Loopyard.Held1 is gone, and runs now"
    end

    test "state in another shape under the same version; init that starts differently" do
      assert restart([{mod("Held1", "state"), state(1, ["a", "b"])}, {mod("Held1", "code"), "2"}]) =~
               "the state of Loopyard.Held1 changed, but not its state version"

      assert restart([{mod("Held1", "starts"), "j"}, {mod("Held1", "code"), "2"}]) =~
               "starts differently"
    end

    test "a new state version with no conversion, or that a handler has" do
      assert restart([{mod("Held1", "state"), state(2, ["b"])}, {mod("Held1", "code"), "2"}]) =~
               "(state version 1 to 2), with no conversion"

      handler = Map.put(state(2, ["b"], [1]), "handler", true)

      assert restart([{mod("Socket", "state"), handler}, {mod("Socket", "code"), "2"}]) =~
               "with no conversion"
    end

    test "a struct whose fields changed, held by something that does not convert" do
      holds =
        alive(%{
          holding: fn ["Elixir.Loopyard.Shape"] ->
            %{"Elixir.Loopyard.Shape" => ["Loopyard.Store"]}
          end
        })

      changes = [{mod("Shape", "struct"), ["a", "b"]}, {mod("Shape", "code"), "2"}]
      assert restart(changes, holds) =~ "Loopyard.Store holds a Loopyard.Shape"
      assert {:hot, _} = plan(changes)
    end

    test "an older format; a step over many files; files kept in memory with no conversion" do
      assert restart([{["format"], 2}]) =~ "newer format (3)"
      big = alive(%{touched: fn 3 -> %{bytes: 65_000_000, kept_by: []} end})
      assert restart([{["format"], 4}], big) =~ "65 MB"
      kept = alive(%{touched: fn 3 -> %{bytes: 1, kept_by: [@held]} end})
      assert restart([{["format"], 4}], kept) =~ "Loopyard.Held1 keeps files"
    end
  end

  test "a state version with its conversion, and a migrate step: hot" do
    kept = alive(%{touched: fn 3 -> %{bytes: 1, kept_by: [@held]} end})

    assert {:hot, %{convert: [%{module: @held, from: 1, to: 2}], migrate: true}} =
             plan(
               [
                 {["format"], 4},
                 {mod("Held1", "state"), state(2, ["b"], [1])},
                 {mod("Held1", "starts"), "j"},
                 {mod("Held1", "code"), "2"}
               ],
               kept
             )
  end

  defp state(version, keys, converts \\ []),
    do: %{"version" => version, "keys" => keys, "converts" => converts, "handler" => false}
end
