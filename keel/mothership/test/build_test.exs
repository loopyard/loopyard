defmodule Keel.BuildTest do
  use ExUnit.Case, async: true
  doctest Keel.Transfer

  test "the build a layer is cut for is the one a running node works out" do
    lib = fn app -> List.to_string(:code.lib_dir(app)) end
    lent = [:ssl, :public_key, :asn1]

    assert Keel.Bundle.build(lib, Keel.closure([:keel], &needs/1), [:keel], nil, lent) ==
             Keel.build(Keel.carried(:keel, [:keel], lent))
  end

  defp needs(app) do
    case :file.consult(~c"#{:code.lib_dir(app)}/ebin/#{app}.app") do
      {:ok, [{:application, ^app, spec}]} ->
        Keyword.get(spec, :applications, []) ++ Keyword.get(spec, :included_applications, [])

      _ ->
        :missing
    end
  end
end
