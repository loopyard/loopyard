defmodule Loopyard.Probes do
  @moduledoc """
  Where the native app's reports of how each screen performed are kept
  (Hyperkit's protocol, "How a screen performs"): `Hyperkit.Probe.FileStore`
  in `probes/reports.jsonl` under Loopyard's own folder, which is only known
  when it runs. `GET /probe` is the newest report for each page, for an agent
  to read.
  """
  @behaviour Hyperkit.Probe

  defp opts, do: [path: Loopyard.path(["probes", "reports.jsonl"])]

  @impl true
  def put(report, by, _opts), do: Hyperkit.Probe.FileStore.put(report, by, opts())

  @impl true
  def latest(_opts), do: Hyperkit.Probe.FileStore.latest(opts())
end
