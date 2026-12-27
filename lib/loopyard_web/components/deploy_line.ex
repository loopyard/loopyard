defmodule LoopyardWeb.DeployLine do
  @moduledoc """
  What the last deploy did, in one calm line on Home and the Machines page
  (`Loopyard.Deploy.Record`): that new code was taken as the server ran, or
  why it started again for it, or that it went back by itself and why; and
  whether a migrate step ran or was undone. Said for a day; one gone back
  from, until the next.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look

  @day 86_400
  # A restart takes a minute or two; one never seen through is not news.
  @restarting 600

  attr :id, :string, required: true
  attr :last, :map, required: true, doc: "`Loopyard.Deploy.Record.last/0`"
  attr :class, :any, default: nil, doc: "where it sits: padding only"

  @doc "The line, or nothing."
  def deploy_line(assigns) do
    assigns = assign(assigns, words: words(assigns.last))

    ~H"""
    <.note :if={@words} id={@id} class={@class} small quiet={!@words.tone}>
      <span class={@words.tone && tone_class(@words.tone)}>{@words.line}</span>
    </.note>
    """
  end

  @doc "`%{line, tone}` for a record, or nil when there is nothing to say."
  def words(record, now \\ System.os_time(:second))
  def words(nil, _now), do: nil

  def words(%{"how" => how, "at" => at} = record, now) do
    age = now - at
    why = record["why"] && String.trim_trailing(record["why"], ".")

    cond do
      how == "hot" and age < @day ->
        say("Loopyard was updated without a restart." <> ran(record))

      how == "restart" and age < @day ->
        say("Loopyard was updated and restarted#{because(why)}." <> ran(record))

      how == "restarting" and age < @restarting ->
        say("Loopyard is restarting for an update#{because(why)}.")

      how == "back" ->
        say(
          "An update was undone#{because(why)}. The version before it runs." <> undone(record),
          :warn
        )

      true ->
        nil
    end
  end

  defp because(nil), do: ""
  defp because(why), do: ": " <> why

  defp ran(%{"migrated" => "ran"}), do: " Its migrate step ran."
  defp ran(_), do: ""
  defp undone(%{"migrated" => "undone"}), do: " What its migrate step changed is restored."
  defp undone(_), do: ""

  defp say(line, tone \\ nil), do: %{line: line, tone: tone}
end
