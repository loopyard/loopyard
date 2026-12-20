defmodule LoopyardRunner.MCP.Footprint do
  @moduledoc """
  Optional folder size for the health tool. Keep one deadline for the
  entire scan, even when entries arrive slowly. Closing the Elixir task
  alone leaves du traversing a large tree until its next write.
  """
  alias LoopyardRunner.OS

  def read(executable \\ System.find_executable("du"), timeout \\ 2_000) do
    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        {:args, ["-x", "-k", "-d", "1", "."]}
      ])

    collect(port, System.monotonic_time(:millisecond) + timeout, [])
  rescue
    _ -> ""
  end

  defp collect(port, deadline, chunks) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining > 0 do
      receive do
        {^port, {:data, bytes}} ->
          collect(port, deadline, [bytes | chunks])

        {^port, {:exit_status, _}} ->
          chunks |> Enum.reverse() |> IO.iodata_to_binary() |> describe()
      after
        remaining -> stop(port)
      end
    else
      stop(port)
    end
  end

  defp stop(port) do
    # Only this call's direct child, while its port still exists.
    case Port.info(port, :os_pid) do
      {:os_pid, pid} -> OS.signal("KILL", [pid])
      nil -> :ok
    end

    "\nThis folder: too large to measure quickly."
  end

  defp describe(out) do
    sizes =
      for line <- String.split(out, "\n", trim: true),
          [kb, path] <- [String.split(line, "\t", parts: 2)],
          {kb, ""} <- [Integer.parse(kb)],
          do: {path, kb}

    {whole, parts} = Enum.split_with(sizes, fn {path, _} -> path == "." end)

    case whole do
      [{_, kb}] ->
        largest =
          parts
          |> Enum.sort_by(&(-elem(&1, 1)))
          |> Enum.take(3)
          |> Enum.filter(fn {_, k} -> k >= 1_048_576 end)
          |> Enum.map_join(", ", fn {p, k} -> "#{String.trim_leading(p, "./")} #{size(k)}" end)

        "\nThis folder: #{size(kb)}" <> if(largest != "", do: " (#{largest}).", else: ".")

      _ ->
        ""
    end
  end

  defp size(kb) when kb >= 1_048_576, do: "#{Float.round(kb / 1_048_576, 1)} GB"
  defp size(kb), do: "#{round(kb / 1024)} MB"
end
