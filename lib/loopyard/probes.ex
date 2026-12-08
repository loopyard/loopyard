defmodule Loopyard.Probes do
  @moduledoc """
  How the pages performed on the native app's screens: the reports Hyperkit's
  probe sends (`<meta name="shell:probe">`, its protocol's "How a screen
  performs"), kept so an agent can read where a page drags instead of
  guessing from a person's description.

  Each report is one line of `probes/reports.jsonl`, with who sent it and
  when it came. The file is started again past 5 MB, the old one kept as
  `reports.1.jsonl`. `latest/1` is the newest report for each page.
  """

  @max_file 5_000_000
  @max_report 200_000

  defp file, do: Loopyard.path(["probes", "reports.jsonl"])

  @doc "Keep a report. Anything but a version-1 report, or a large one, is dropped."
  def put(%{"v" => 1} = report, by) do
    line = Jason.encode!(Map.merge(report, %{"by" => by, "received" => Loopyard.now()}))

    if byte_size(line) <= @max_report do
      File.mkdir_p!(Path.dirname(file()))
      rotate()
      File.write!(file(), [line, "\n"], [:append])
      :ok
    else
      :error
    end
  end

  def put(_report, _by), do: :error

  @doc "The newest report for each page (by its path), newest first, from the last `lines` kept."
  def latest(lines \\ 2000) do
    case File.read(file()) do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.take(-lines)
        |> Enum.flat_map(fn line ->
          case Jason.decode(line) do
            {:ok, %{} = report} -> [report]
            _ -> []
          end
        end)
        |> Enum.reverse()
        |> Enum.uniq_by(&page/1)

      _ ->
        []
    end
  end

  # A page by its path: an agent's chat is one page whatever its query.
  defp page(%{"url" => url}) when is_binary(url), do: URI.parse(url).path
  defp page(_), do: nil

  defp rotate do
    case File.stat(file()) do
      {:ok, %{size: size}} when size > @max_file ->
        File.rename(file(), Loopyard.path(["probes", "reports.1.jsonl"]))

      _ ->
        :ok
    end
  end
end
