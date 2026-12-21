defmodule KeelTest do
  use ExUnit.Case, async: true
  doctest Keel
  doctest Keel.Transfer

  test "a kernel's build: the same for the same code, another for another" do
    carried = Keel.carried(:keel, [:keel, :tether])
    assert Keel.build(carried) =~ ~r/\A[0-9a-f]{16}\z/
    assert Keel.build(%{carried | erts: "0.0"}) != Keel.build(carried)
    [{app, [{mod, _md5} | mods]} | rest] = carried.exact

    assert Keel.build(%{carried | exact: [{app, [{mod, <<0::128>>} | mods]} | rest]}) !=
             Keel.build(carried)
  end

  test "the build a bundle is cut for is the one a running kernel works out" do
    lib = fn app -> List.to_string(:code.lib_dir(app)) end

    assert Keel.Bundle.build(lib, Keel.closure([:keel], &needs/1), [:keel, :tether]) ==
             Keel.build(Keel.carried(:keel, [:keel, :tether]))
  end

  defp needs(app) do
    case :file.consult(~c"#{:code.lib_dir(app)}/ebin/#{app}.app") do
      {:ok, [{:application, ^app, spec}]} ->
        Keyword.get(spec, :applications, []) ++ Keyword.get(spec, :included_applications, [])

      _ ->
        :missing
    end
  end

  test "what a kernel cannot run, in words" do
    about = Keel.about(Keel.carried(:keel, [:keel]))

    needs = %{
      "contract" => 1,
      "otp" => about["otp"],
      "elixir" => about["elixir"],
      "build" => about["build"]
    }

    assert Keel.cannot_run(needs, about) == nil
    assert Keel.cannot_run(%{needs | "otp" => "1"}, about) =~ "OTP 1"
    assert Keel.cannot_run(%{needs | "build" => "x"}, about) =~ "cut for another kernel"
    assert Keel.cannot_run(%{needs | "contract" => 9}, about) =~ "contract 9"
    assert Keel.cannot_run(nil, about) =~ "says nothing"
  end
end
