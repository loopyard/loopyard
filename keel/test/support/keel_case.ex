defmodule Keel.Case do
  @moduledoc false
  # Each test a store of its own, in /tmp, removed after.
  use ExUnit.CaseTemplate

  using do
    quote do
      import Keel.Case
      alias Keel.{Contract, Loader, Store, TestBundles, TestMothership, Transfer}
    end
  end

  setup do
    root = Path.join(System.tmp_dir!(), "keel-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    File.chmod!(root, 0o700)
    on_exit(fn -> File.rm_rf!(root) end)
    {:ok, root: root, store: Path.join(root, "store"), out: Path.join(root, "out")}
  end

  @doc "What these tests' kernel carries: Keel and Tether, by their modules."
  def carried, do: Keel.carried(:keel, [:keel, :tether])

  @doc "Wait until `fun` is truthy; fail with `what` if it never is."
  def eventually(fun, what \\ "the condition", tries \\ 400) do
    cond do
      value = fun.() -> value
      tries == 0 -> ExUnit.Assertions.flunk("#{what} never became true")
      true -> Process.sleep(25) && eventually(fun, what, tries - 1)
    end
  end

  def started?, do: List.keymember?(Application.started_applications(), :demo_app, 0)
end
