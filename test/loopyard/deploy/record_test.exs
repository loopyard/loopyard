defmodule Loopyard.Deploy.RecordTest do
  # What the pages say of the last deploy, and the program asking for one.
  use Loopyard.Case, async: false

  alias Loopyard.Deploy.{Loop, Record}
  alias LoopyardWeb.DeployLine

  setup do
    file = Loopyard.path("deploy.json")
    was = File.read(file)

    on_exit(fn ->
      case was do
        {:ok, text} -> File.write!(file, text)
        _ -> File.rm(file)
      end
    end)

    File.rm(file)
    :ok
  end

  defp line, do: (words = DeployLine.words(Record.last())) && words.line

  test "a first start says nothing; the same build started again changes nothing" do
    Record.started("one", %{})
    assert Record.last()["how"] == "first"
    assert line() == nil
    Record.started("one", %{})
    assert Record.last()["how"] == "first"
  end

  test "taken as it ran, with its migrate step" do
    Record.started("one", %{})
    Record.write(%{"how" => "hot", "build" => "two", "migrated" => "ran"})
    assert line() == "Loopyard was updated without a restart. Its migrate step ran."
    # Started again later, with what it runs: still that deploy.
    Record.started("two", %{})
    assert Record.last()["how"] == "hot"
    day = System.os_time(:second) + 90_000
    assert DeployLine.words(Record.last(), day) == nil
  end

  test "a restart, with why, before and after it" do
    Record.started("one", %{})

    Record.write(%{
      "how" => "restarting",
      "build" => "two",
      "from" => "one",
      "why" => "jason changed (1.4.4 to 1.5.0)"
    })

    assert line() == "Loopyard is restarting for an update: jason changed (1.4.4 to 1.5.0)."
    Record.started("two", %{"state" => "trying"})

    assert line() ==
             "Loopyard was updated and restarted: jason changed (1.4.4 to 1.5.0). Its migrate step ran."
  end

  test "a restart that did not come about: the one before was put back" do
    Record.started("one", %{})
    Record.write(%{"how" => "restarting", "build" => "two", "from" => "one"})
    Record.started("one", %{"state" => "restored", "marked" => System.os_time(:second)})
    # The same build came back, and it was asked for another.
    assert Record.last()["how"] == "back"

    assert line() ==
             "An update was undone: it did not start. The version before it runs. What its migrate step changed is restored."
  end

  test "a rollback, or a new build that ended too soon: undone, with its migrate step" do
    Record.started("one", %{})
    Record.started("two", %{"state" => "trying", "at" => System.os_time(:second)})
    assert line() == "Loopyard was updated and restarted. Its migrate step ran."
    Record.started("one", %{"state" => "restored", "marked" => System.os_time(:second)})

    assert line() ==
             "An update was undone. The version before it runs. What its migrate step changed is restored."

    # Started again: still that. The next deploy is a new one.
    Record.started("one", %{"state" => "restored", "marked" => System.os_time(:second)})
    assert Record.last()["how"] == "back"
    Record.started("two", %{})
    assert line() == "Loopyard was updated and restarted."

    Record.write(%{"how" => "hot", "build" => "three", "from" => "two"})
    Record.started("two", %{})
    assert line() == "An update was undone. The version before it runs."
  end

  test "an undo of an older deploy is not this one's, and another build is no going back" do
    Record.started("one", %{})
    Record.write(%{"how" => "restarting", "build" => "two", "from" => "one"})
    old = %{"state" => "restored", "marked" => System.os_time(:second) - 100}
    Record.started("one", old)
    assert %{"how" => "back", "migrated" => nil} = Record.last()

    Record.write(%{"how" => "restarting", "build" => "two", "from" => "one"})
    Record.started("three", old)
    assert %{"how" => "restart", "migrated" => nil} = Record.last()
  end

  test "gone back from: why, until the next" do
    Record.write(%{
      "how" => "back",
      "build" => "two",
      "from" => "one",
      "why" => "Loopyard.Updates.handle_call/3: broken",
      "migrated" => "undone"
    })

    words = DeployLine.words(Record.last(), System.os_time(:second) + 90_000)
    assert words.tone == :warn
    assert words.line =~ "An update was undone: Loopyard.Updates.handle_call/3: broken."
  end

  test "a server not started from a packed build says it needs a restart" do
    me = self()
    # Its record names the build asking, which here has none.
    assert Loopyard.Deploy.Client.run(&send(me, {:said, &1})) == 10
    assert_received {:said, text}
    assert text =~ "This one needs a restart: this server was not started from a packed build."
  end

  test "one asked for while another is taken is told so, every time" do
    was = :sys.get_state(Loopyard.Deploy)
    on_exit(fn -> :sys.replace_state(Loopyard.Deploy, fn _ -> was end) end)
    :sys.replace_state(Loopyard.Deploy, &%{&1 | taking: make_ref()})
    me = self()

    for _ <- 1..20 do
      assert Loopyard.Deploy.Client.run(&send(me, {:said, &1})) == 11
      assert_receive {:said, "Another build is being taken now."}
    end
  end

  test "a loop told of new code goes round to it" do
    me = self()

    pid =
      spawn(fn ->
        Loop.mark()
        send(me, :ready)
        receive(do: (:new_code -> send(me, :told)))
      end)

    assert_receive :ready
    Loop.nudge()
    assert_receive :told
    refute Process.alive?(pid) and Process.info(pid, :messages) == {:messages, [:new_code]}
  end
end
