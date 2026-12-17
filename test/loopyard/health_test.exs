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
    machine = Loopyard.Machines.local()
    agent = %Loopyard.Agent{id: "nobody", machine_id: machine.id, account_id: nil}
    text = Health.summary(agent)
    assert text =~ "#{machine.name} (yours)"
    assert text =~ "working"
  end

  test "the other agents are one line each, never this one, and no conversation" do
    a = %Loopyard.Agent{
      id: "ag-mail-#{System.unique_integer([:positive])}",
      name: "Email",
      group: "Boringware",
      folder: "~/Projects/email",
      machine_id: "none"
    }

    Loopyard.Store.put(a)
    me = %Loopyard.Agent{id: "me", machine_id: "none"}
    text = Health.others(me)
    assert text =~ "- Email (Boringware), ~/Projects/email: idle."
    refute Health.others(a) =~ "- Email"
  after
    for a <- Loopyard.Agents.list(),
        a.name == "Email",
        do: Loopyard.Store.delete(Loopyard.Agent, a.id)
  end
end
