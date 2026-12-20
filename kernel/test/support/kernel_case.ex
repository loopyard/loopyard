defmodule LoopyardKernel.Case do
  @moduledoc false
  # Each test a home of its own, in /tmp, removed after.
  use ExUnit.CaseTemplate

  using do
    quote do
      import LoopyardKernel.Case
    end
  end

  setup do
    home = Path.join(System.tmp_dir!(), "kernel-home-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf!(home) end)
    {:ok, home: home}
  end
end
