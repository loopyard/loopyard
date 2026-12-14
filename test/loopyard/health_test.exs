defmodule Loopyard.HealthTest do
  use ExUnit.Case, async: false

  alias Loopyard.Health

  test "the note says each alarm once, and none says nothing" do
    assert Health.note([]) == nil

    note =
      Health.note([
        {{:disk, "m1", :bad},
         "Studio's disk has 12 GB free: agents and builds stop when it fills."}
      ])

    assert note =~ "Loopyard: Studio's disk has 12 GB free"
    assert note =~ "health tool"
  end

  test "the summary names the machines and who else is working" do
    agent = %Loopyard.Agent{id: "nobody", machine_id: "none", account_id: nil}
    text = Health.summary(agent)
    assert is_binary(text)
    assert text =~ "working"
  end
end
