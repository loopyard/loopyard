defmodule Loopyard.TestProgram do
  @moduledoc """
  For tests: a packed program around a stand-in for the runtime, made by
  the same code `mix package` uses (`rel/launcher.sh`, `rel/macos/`).
  """

  # Loaded when asked for (`macos/0`), as `mix package` does.
  @compile {:no_warn_undefined, LoopyardPack.MacOS}

  @doc "How this system's program is packed: `:native` on a Mac, else `:script`."
  def how, do: if(match?({:unix, :darwin}, :os.type()), do: :native, else: :script)

  @doc "The bytes of a program of build `id`, unpacking to what is in `stage` (its `erts-0/bin/erl`)."
  def pack(stage, id, how \\ how()) do
    more = if how == :native, do: macos().prepare(stage, "1.0.0"), else: []
    payload = stage <> ".tar.gz"
    {_, 0} = System.cmd("tar", ["-czf", payload, "-C", stage, "erts-0" | more])

    launcher =
      Path.expand("../../rel/launcher.sh", __DIR__)
      |> File.read!()
      |> String.replace("@ID@", id)
      |> String.replace("@ERTS@", "0")
      |> String.replace("@VSN@", "0")

    lines = launcher |> String.split("\n") |> length()
    launcher = String.replace(launcher, "@PAYLOAD_LINE@", Integer.to_string(lines))

    if how == :native do
      File.mkdir_p!(stage <> "-out")
      file = Path.join(stage <> "-out", "loopyard")
      # `pack/5` works in a folder beside the payload: one per build.
      own = Path.join(stage <> "-out", "payload")
      File.rename!(payload, own)
      macos().pack(file, launcher, own, id, "1.0.0")
      File.read!(file)
    else
      launcher <> File.read!(payload)
    end
  end

  @doc "`rel/macos/pack.exs`, as `mix package` loads it."
  def macos do
    module = LoopyardPack.MacOS

    :global.trans({__MODULE__, self()}, fn ->
      unless Code.ensure_loaded?(module),
        do: Code.require_file(Path.expand("../../rel/macos/pack.exs", __DIR__))
    end)

    module
  end
end
