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
end
