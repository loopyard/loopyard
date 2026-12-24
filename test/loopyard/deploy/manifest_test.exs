defmodule Loopyard.Deploy.ManifestTest do
  # What a module's facts change with, and what they do not.
  use ExUnit.Case, async: false

  alias Loopyard.Deploy.Manifest

  @text """
  defmodule Loopyard.ManifestSample do
    @behaviour GenServer
    use Loopyard.StateVersion, version: 1, keys: [:a]
    def init(a), do: {:ok, start(a)}
    defp start(a), do: %{a: a, m: %{x: 1, y: 2}}
    def handle_call(:a, _, s), do: {:reply, s.a, s}
    def path, do: "ROOT/priv"
  end
  """

  defp facts(text, root \\ "/one") do
    dir = Path.join(System.tmp_dir!(), "manifest-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    text = String.replace(text, "ROOT", root)
    name = "Loopyard.ManifestSample"
    [{module, beam}] = Code.compile_string(text, Path.join(root, "lib/a.ex"))
    file = Path.join(dir, "Elixir.#{name}.beam")
    File.write!(file, beam)
    facts = Manifest.module(file, root)
    :code.purge(module)
    :code.delete(module)
    facts
  end

  setup do
    # As a build has it; mix test compiles its own files without.
    was = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)
    Code.put_compiler_option(:ignore_module_conflict, true)

    on_exit(fn ->
      Code.put_compiler_option(:debug_info, was)
      Code.put_compiler_option(:ignore_module_conflict, false)
    end)
  end

  test "the same source says the same, wherever it is built and whatever lines it moved to" do
    assert facts(@text) == facts(@text)
    assert facts(@text) == facts(@text, "/another/folder")
    assert facts(@text) == facts("\n\n# A comment.\n" <> @text)
  end

  test "code that changed says so, and a process that starts differently apart from it" do
    was = facts(@text)
    now = facts(String.replace(@text, "{:reply, s.a, s}", "{:reply, s.a + 1, s}"))
    assert now["code"] != was["code"]
    assert now["starts"] == was["starts"]

    # A function that init/1 leads to.
    now = facts(String.replace(@text, "y: 2", "y: 3"))
    assert now["starts"] != was["starts"]
  end

  test "every module of the server can be told" do
    ebin = Application.app_dir(:loopyard, "ebin")
    beams = Path.wildcard(Path.join(ebin, "*.beam"))
    assert length(beams) > 200
    facts = Map.new(beams, &{Path.basename(&1, ".beam"), Manifest.module(&1, File.cwd!())})
    assert Enum.all?(facts, fn {_, f} -> byte_size(f["code"]) == 32 end)
    # How each long-lived part starts is known, or it could change unnoticed.
    for name <- ~w(Loopyard.Updates Loopyard.Machines Loopyard.Agents.Server),
        do: assert(facts["Elixir." <> name]["starts"], name)

    assert %{"struct" => fields} = facts["Elixir.Loopyard.Machine"]
    assert "id" in fields and "name" in fields
  end

  test "the shape of a map a state holds counts as the state's" do
    more = String.replace(@text, "keys: [:a]", "keys: [:a], inner: [a: [:x, :y]]")
    assert facts(more)["state"]["keys"] == ["a", "a.x", "a.y"]
  end

  test "of the launcher only how it starts the server's VM counts" do
    text = File.read!("rel/launcher.sh")
    flags = Manifest.flags(text)
    assert flags =~ "+fnu" and flags =~ "standard_io_encoding"
    assert Manifest.flags(String.replace(text, "#!/bin/sh", "#!/bin/sh\n# more")) == flags
    refute Manifest.flags(String.replace(text, "+fnu", "+fnl")) == flags
    # One it cannot be found in is not packed.
    assert_raise MatchError, fn -> Manifest.flags("echo no") end
  end

  test "its role, its state version and its struct" do
    assert %{
             "roles" => ["GenServer"],
             "state" => %{"version" => 1, "keys" => ["a"], "converts" => [], "handler" => false}
           } = facts(@text)

    assert %{"struct" => ["a", "b"]} =
             facts("defmodule Loopyard.ManifestSample do\n defstruct [:b, :a]\nend")
  end
end
