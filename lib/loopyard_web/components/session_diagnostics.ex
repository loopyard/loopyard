defmodule LoopyardWeb.SessionDiagnostics do
  @moduledoc """
  What needs saying about the agent's current process, under the column's
  own rows for its harness and tools (`harness/1`).
  """
  use LoopyardWeb, :html

  attr :session, :map, required: true

  def diagnostics(assigns) do
    assigns = assign(assigns, :report, assigns.session.diagnostics)

    ~H"""
    <div
      :if={@report.phase != :idle}
      id="session-diagnostics"
      class="space-y-near empty:hidden"
    >
      <p :if={@report.delayed} class={["text-meta", tone_class(:warn)]}>
        Waiting for the agent to confirm a request. Restarting ends active work.
      </p>
      <p :if={@report.tools == :down and !@report.repair} class={["text-meta", quiet_class()]}>
        If the connection stays down, restart the agent after active work finishes.
      </p>
      <.button
        :if={@report.repair}
        id="reconnect-tools"
        phx-click="reconnect_tools"
        phx-value-generation={@session.token}
        data-confirm={@report.repair.confirm}
        disabled={!@session.ready}
      >Reconnect tools</.button>
      <p :if={@report.repair && !@session.ready} class={["text-meta", quiet_class()]}>
        Reconnect when the agent is ready.
      </p>
      <p :if={@report.restart_hint} class={["text-meta", quiet_class()]}>
        No session controls or commands reported. After a runner update, restart this agent to load them.
      </p>
    </div>
    """
  end

  @doc "The harness and its version, and its tools' state, as words: the column's rows."
  def harness(session) do
    report = session.diagnostics

    {report.cli && report.cli <> ((report.version && " " <> report.version) || ""),
     connection(report.tools), report.tools}
  end

  defp connection(:offline), do: "Machine disconnected"
  defp connection(:inactive), do: "Disconnecting"
  defp connection(:unknown), do: "Tool connection unconfirmed"
  defp connection(:repairing), do: "Reconnecting tools…"
  defp connection(:down), do: "Tools disconnected"
  defp connection(:connected), do: "Tools connected"
end
