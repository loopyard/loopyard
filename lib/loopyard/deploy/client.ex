defmodule Loopyard.Deploy.Client do
  @moduledoc """
  The new program's side of a deploy: `loopyard server take`, run beside
  the server it asks (`Loopyard.Deploy`). It has the new code, so the
  home's migrate steps run here (`Loopyard.Format`), as they do when the
  program starts as the server; and conversions are rehearsed here first.

  Its exit status says what became of it:

      0   taken as the server runs
      10  the server has to start again for it: nothing was touched
      11  tried, or could not be, and the server runs on as it was
      12  the server is not well: start the build that was there
      1   no server here can be asked
  """

  alias Loopyard.{Format, Snapshot}
  alias Loopyard.Deploy.Switch

  # Longer than getting ready, the switch, the trial and going back.
  @most_ms 180_000
  # The server holds still meanwhile, and waits a second longer than this.
  @step_ms 4_000

  @doc "Ask the server running out of this home to take this program's build."
  def run(say) do
    with {:ok, socket} <-
           :gen_tcp.connect(
             {:local, Loopyard.Deploy.socket()},
             0,
             [:binary, active: false, packet: 4],
             2_000
           ),
         :ok <- send_json(socket, %{"take" => this()}) do
      talk(socket, say)
    else
      _ ->
        say.("The server cannot be asked to take it as it runs.")
        1
    end
  end

  defp this do
    %{
      "root" => Loopyard.Deploy.root(),
      "exe" => System.get_env("LOOPYARD_EXE"),
      "build" => LoopyardRunner.Upgrade.own()
    }
  end

  defp talk(socket, say) do
    with {:ok, text} <- :gen_tcp.recv(socket, 0, @most_ms),
         {:ok, message} <- JSON.decode(text) do
      case message do
        %{"done" => done} ->
          done(done, message, say)

        %{"ask" => what} ->
          send_json(socket, Map.put(answer(what, message), "n", message["n"]))
          talk(socket, say)
      end
    else
      _ ->
        say.("The server stopped answering while it took the new code.")
        12
    end
  end

  defp answer("ahead", %{"from" => from}) do
    ahead = Format.ahead(from)

    %{
      "bytes" => Snapshot.size(Loopyard.home(), ahead.touches),
      "kept_by" => Enum.map(ahead.kept_by, &Atom.to_string/1)
    }
  end

  # One cut short here leaves its snapshot, which "back" restores.
  defp answer("migrate", _) do
    {pid, ref} = spawn_monitor(fn -> exit({:did, Format.upgrade(Loopyard.home())}) end)

    receive do
      {:DOWN, ^ref, _, _, {:did, result}} -> answered(result)
      {:DOWN, ^ref, _, _, reason} -> answered({:error, inspect(reason, limit: 5)})
    after
      @step_ms ->
        Process.exit(pid, :kill)
        receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
        answered({:error, "its migrate step took longer than #{div(@step_ms, 1000)} s"})
    end
  end

  defp answer("back", _) do
    case Format.back(Loopyard.home()) do
      {:ok, _} -> %{"ok" => true}
      error -> answered(error)
    end
  end

  defp answer("rehearse", %{"states" => states}),
    do: states |> Base.decode64!() |> Switch.rehearsed() |> answered()

  defp answered(:ok), do: %{"ok" => true}
  defp answered({:error, text}), do: %{"error" => text}

  defp done("taken", message, say) do
    ran = if message["migrated"] == "ran", do: " Its migrate step ran.", else: ""

    say.(
      "Taken by the running server in #{Float.round(message["ms"] / 1000, 1)} s: links, terminals " <>
        "and agents ran on.#{ran}"
    )

    0
  end

  defp done("restart", message, say) do
    say.("This one needs a restart: #{Enum.join(message["why"], "; ")}.")
    10
  end

  defp done("back", message, say) do
    undone =
      if message["migrated"] == "undone",
        do: " What its migrate step changed is restored.",
        else: ""

    say.("Gone back from by the server itself: #{Enum.join(message["why"], "; ")}.#{undone}")
    11
  end

  defp done("busy", message, say) do
    say.(Enum.join(message["why"], " "))
    11
  end

  defp done(_unwell, message, say) do
    say.("The server is not well after it: #{Enum.join(message["why"], "; ")}.")
    12
  end

  defp send_json(socket, map), do: :gen_tcp.send(socket, JSON.encode!(map))
end
