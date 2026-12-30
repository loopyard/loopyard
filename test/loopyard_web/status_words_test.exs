defmodule LoopyardWeb.StatusWordsTest do
  use ExUnit.Case, async: true

  import LoopyardWeb.UI.Look, only: [status_words: 1]

  test "a turn over with sub-agents or commands still going is at work, not ready" do
    assert status_words(%{phase: :ready, agents: 1, commands: 1, background: 0}) ==
             {"1 sub-agent · 1 command", :live}

    assert status_words(%{phase: :ready, agents: 0, commands: 0, background: 2}) ==
             {"In the background", :live}

    assert status_words(%{phase: :ready, agents: 0, commands: 0, background: 0}) ==
             {"Ready", :good}
  end

  test "an agent stopped by a limit says which and when it goes on" do
    soon = (System.system_time(:second) + 2 * 3_600 - 60) * 1_000

    assert status_words(%{
             limited: %{text: "You've hit your 5-hour limit · resets 7pm", resets: soon}
           }) ==
             {"5-hour limit", :quiet}

    assert status_words(%{limited: %{text: "You've hit your weekly limit", resets: nil}}) ==
             {"Weekly limit", :quiet}

    assert status_words(%{
             limited: %{text: "You've hit your Fable limit · resets Dec 12", resets: nil}
           }) ==
             {"Fable limit", :quiet}

    assert status_words(%{limited: %{text: "Claude's limit is reached.", resets: nil}}) ==
             {"Plan limit reached", :quiet}
  end

  test "an account that cannot sign in is said over a waiting message, not over work" do
    out = %{signed_out: true, background: 0, queued: 1}
    assert status_words(Map.put(out, :phase, :idle)) == {"Can't sign in", :bad}
    assert status_words(Map.put(out, :phase, :ready)) == {"Can't sign in", :bad}
    assert {"Working", :live} = status_words(Map.put(out, :phase, :working))

    assert {"In the background", :live} =
             status_words(%{out | background: 1} |> Map.put(:phase, :ready))

    assert {"Machine offline", :bad} =
             status_words(Map.merge(out, %{phase: :idle, online: false}))
  end
end
