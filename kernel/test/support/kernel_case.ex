defmodule LoopyardKernel.Case do
  @moduledoc false
  # Each test a home of its own, in /tmp, removed after.
  use ExUnit.CaseTemplate

  using do
    quote do
      import LoopyardKernel.Case
      alias LoopyardKernel.{Contract, Loader, Store, TestBundles, TestServer, Transfer}
    end
  end

  setup do
    home = Path.join(System.tmp_dir!(), "kernel-home-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    Application.put_env(:loopyard_kernel, :home, home)

    on_exit(fn ->
      Application.delete_env(:loopyard_kernel, :home)
      File.rm_rf!(home)
    end)

    {:ok, home: home}
  end

  @doc "Wait until `fun` is truthy; fail with `what` if it never is."
  def eventually(fun, what \\ "the condition", tries \\ 400) do
    cond do
      value = fun.() -> value
      tries == 0 -> ExUnit.Assertions.flunk("#{what} never became true")
      true -> Process.sleep(25) && eventually(fun, what, tries - 1)
    end
  end
end
