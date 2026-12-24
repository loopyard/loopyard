defmodule Loopyard.Deploy.Record do
  @moduledoc """
  What the last deploy did, for the one line the pages say
  (`LoopyardWeb.DeployLine`): kept in the home (`deploy.json`), since a
  restart is part of it.

  `how` is `"hot"` (taken as it ran), `"restart"` (started again for it),
  `"restarting"` (about to), `"first"` (no deploy: its first start), or
  `"back"` (gone back from, by itself or by a rollback); `build` the
  deploy's, `from` the one before it; `why` a phrase or nil; `migrated` is
  `"ran"`, `"undone"` or nil.
  """

  defp file, do: Loopyard.path("deploy.json")

  @doc "The last deploy, or nil."
  def last do
    with {:ok, text} <- File.read(file()),
         {:ok, %{"how" => _, "at" => _} = map} <- Jason.decode(text),
         do: map,
         else: (_ -> nil)
  end

  def write(facts) do
    record = Map.merge(%{"at" => System.os_time(:second), "why" => nil, "migrated" => nil}, facts)
    Loopyard.write_private!(file(), Jason.encode_to_iodata!(record, pretty: true))
    Loopyard.broadcast("machines", {:machines, :changed})
    record
  end

  @doc """
  Said once as a server starts, with its own build and what became of the
  home's snapshot: a restart that was announced came about, or the build
  before was put back.
  """
  def started(build, snapshot) do
    last = last()

    cond do
      build == nil ->
        last

      # The build that was there when the other was asked for is back.
      last && last["how"] == "restarting" && last["from"] == build &&
          System.os_time(:second) - last["at"] < 600 ->
        back(last, build, snapshot, "it did not start")

      running(last) == build ->
        last

      # A rollback, or it ended before it had proved itself.
      last && last["from"] == build ->
        back(last, build, snapshot, nil)

      true ->
        write(%{
          "how" => if(last, do: "restart", else: "first"),
          "build" => build,
          "from" => running(last),
          "why" => if(last && last["how"] == "restarting", do: last["why"]),
          "migrated" => if(snapshot["state"] == "trying", do: "ran")
        })
    end
  end

  defp back(last, build, snapshot, why) do
    write(%{
      "how" => "back",
      "build" => last["build"],
      "from" => build,
      "why" => why,
      "migrated" => if(undone?(snapshot, last), do: "undone")
    })
  end

  # Of that deploy, not one before it.
  defp undone?(%{"state" => "restored", "marked" => at}, last), do: at >= last["at"]
  defp undone?(_, _), do: false

  # The build the server ran once that deploy was over.
  defp running(%{"how" => how, "build" => build}) when how in ["hot", "restart", "first"],
    do: build

  defp running(%{"how" => _, "from" => from}), do: from
  defp running(_), do: nil
end
