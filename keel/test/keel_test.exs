defmodule KeelTest do
  use ExUnit.Case, async: true
  doctest Keel

  test "a boot layer's build: the same for the same code, another for another" do
    carried = Keel.carried(:keel, [:keel], [:ssl])
    assert Keel.build(carried) =~ ~r/\A[0-9a-f]{16}\z/
    assert Keel.build(%{carried | erts: "0.0"}) != Keel.build(carried)
    [{app, [{mod, _md5} | mods]} | rest] = carried.exact

    assert Keel.build(%{carried | exact: [{app, [{mod, <<0::128>>} | mods]} | rest]}) !=
             Keel.build(carried)

    # What it lends is named by its version, without being loaded for it.
    assert List.keyfind(carried.versions, :ssl, 0) |> elem(1) =~ ~r/^\d/
    assert Keel.build(Keel.carried(:keel, [:keel])) != Keel.build(carried)
  end

  test "what a node cannot run, in words" do
    about = Keel.about(Keel.carried(:keel, [:keel]))
    needs = Map.put(Map.take(about, ~w(otp elixir build)), "on", "none")
    assert Keel.cannot_run(needs, about) == nil
    assert Keel.cannot_run(%{needs | "otp" => "1"}, about) =~ "OTP 1"
    assert Keel.cannot_run(%{needs | "build" => "x"}, about) =~ "cut for another boot layer"
    assert Keel.cannot_run(needs, about, String.duplicate("a", 64)) =~ "cut to stand on none"
    assert Keel.cannot_run(nil, about) =~ "says nothing"
  end

  # The one thing that must stay true of the boot layer: it boots from disk
  # and opens no connection. Read from its beams, so a call added anywhere
  # in it is found.
  test "no module of the boot layer calls anything that opens a connection" do
    {:ok, mods} = :application.get_key(:keel, :modules)
    assert Keel.Stack in mods

    for mod <- mods do
      {:ok, {^mod, [imports: imports]}} = :beam_lib.chunks(:code.which(mod), [:imports])
      called = imports |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

      network =
        ~w(ssl gen_tcp gen_udp gen_sctp socket inet inet_res httpc net_kernel net_adm erpc rpc)a

      assert called -- (called -- network) == [], inspect(mod)
      refute Enum.any?(called, &String.starts_with?(Atom.to_string(&1), "Elixir.Tether"))
    end

    assert Keel.closure([:keel], fn app ->
             case Application.load(app) do
               {:error, {:already_loaded, _}} -> Application.spec(app, :applications)
               :ok -> Application.spec(app, :applications)
             end
           end)
           |> Enum.sort() == [:compiler, :crypto, :elixir, :keel, :kernel, :logger, :stdlib]
  end

  # A line of prose must not be a new program for every machine.
  test "a comment or a doc changes no module's fingerprint" do
    for {mod, path} <- [{Keel.Stack, "lib/keel/stack.ex"}, {Keel.Store, "lib/keel/store.ex"}] do
      source = File.read!(path)
      md5 = mod.module_info(:md5)
      [head, rest] = String.split(source, "@moduledoc \"\"\"\n", parts: 2)
      moved = "# more\n\n#{head}@moduledoc \"\"\"\n  More words.\n\n#{rest}"

      code = """
      Code.compiler_options(ignore_module_conflict: true)
      [{mod, bin} | _] = Code.compile_string(IO.read(:stdio, :eof), "lib/other.ex")
      {:ok, {^mod, md5}} = :beam_lib.md5(bin)
      IO.write(:stderr, Base.encode16(md5))
      """

      ebin = :keel |> :code.lib_dir() |> Path.join("ebin")
      file = Path.join(System.tmp_dir!(), "keel-md5-#{System.unique_integer([:positive])}.ex")
      File.write!(file, moved)

      {out, 0} =
        System.cmd("sh", ["-c", ~s(elixir -pa "$1" -e "$2" <"$3"), "x", ebin, code, file],
          stderr_to_stdout: true
        )

      File.rm!(file)
      assert out =~ Base.encode16(md5), inspect(mod)
    end
  end
end
