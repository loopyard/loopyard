defmodule Loopyard.Format.PeopleAreTheirIdsTest do
  use ExUnit.Case, async: true

  alias Loopyard.Format.PeopleAreTheirIds

  setup do
    home = Path.join(System.tmp_dir!(), "ly-people-ids-" <> Loopyard.new_id())
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf!(home) end)
    %{home: home}
  end

  defp person(home, id, name) do
    File.mkdir_p!(Path.join(home, "people"))

    File.write!(
      Path.join([home, "people", id <> ".json"]),
      Jason.encode!(%{id: id, name: name, role: "owner", created_at: 1})
    )
  end

  defp log(home, agent, lines) do
    File.mkdir_p!(Path.join([home, "agents", agent]))
    File.write!(Path.join([home, "agents", agent, "log.jsonl"]), Enum.map(lines, &[&1, "\n"]))
  end

  defp read_log(home, agent) do
    home
    |> Path.join("agents/#{agent}/log.jsonl")
    |> File.read!()
    |> String.split("\n", trim: true)
  end

  test "a home with nobody in it is left as it is", %{home: home} do
    assert PeopleAreTheirIds.run(home) == :ok
    refute File.exists?(Path.join(home, "settings.json"))
  end

  test "with one person, every name ever written is theirs", %{home: home} do
    person(home, "p1", "Brad Gessler")

    File.write!(
      Path.join(home, "settings.json"),
      Jason.encode!(%{
        "agents_order:brad g" => "groups",
        "agents_order:brad gessler" => "attention",
        "loopyard_name" => "Studio"
      })
    )

    untouched = ~s({"k":"out","m":{"by":"Brad G","x":1},"n":1})

    log(home, "a1", [
      ~s({"by":"Brad G","d":false,"k":"in","n":2}),
      untouched,
      ~s({"approved":true,"by":"brad gessler","e":"decided","k":"note","n":3}),
      ~s({"auto":true,"by":null,"e":"decided","k":"note","n":4}),
      ~s({"by":"Claude","k":"in","n":5})
    ])

    assert PeopleAreTheirIds.run(home) == :ok

    # The choice made under the name the person has now wins.
    assert Jason.decode!(File.read!(Path.join(home, "settings.json"))) == %{
             "agents_order:p1" => "attention",
             "loopyard_name" => "Studio"
           }

    assert [first, ^untouched, third, fourth, fifth] = read_log(home, "a1")
    # Only the author changes; the rest of the line keeps its order.
    assert first == ~s({"by":"p1","d":false,"k":"in","n":2})
    assert Jason.decode!(third)["by"] == "p1"
    assert Jason.decode!(fourth)["by"] == nil
    assert Jason.decode!(fifth)["by"] == "p1"

    # Run again (a step must be safe to): nothing more changes.
    assert PeopleAreTheirIds.run(home) == :ok
    assert read_log(home, "a1") == [first, untouched, third, fourth, fifth]
  end

  test "with several people, a name goes to the one who has it now", %{home: home} do
    person(home, "p1", "Ana")
    person(home, "p2", "Bo")

    File.write!(
      Path.join(home, "settings.json"),
      Jason.encode!(%{"agents_order:bo" => "groups", "agents_order:cy" => "groups"})
    )

    log(home, "a1", [
      ~s({"by":"ana","k":"in","n":1}),
      ~s({"by":"Bo","k":"in","n":2}),
      ~s({"by":"Cy","k":"in","n":3})
    ])

    File.mkdir_p!(Path.join(home, "probes"))
    File.write!(Path.join(home, "probes/reports.jsonl"), ~s({"by":"Ana","url":"/"}\n))

    assert PeopleAreTheirIds.run(home) == :ok

    # A choice nobody can be found for is no one's to read: dropped.
    assert Jason.decode!(File.read!(Path.join(home, "settings.json"))) == %{
             "agents_order:p2" => "groups"
           }

    # A name nobody has now stays as it was: it is shown as someone no
    # longer here, since it is no one's id.
    assert Enum.map(read_log(home, "a1"), &Jason.decode!(&1)["by"]) == ["p1", "p2", "Cy"]
    assert File.read!(Path.join(home, "probes/reports.jsonl")) == ~s({"by":"p1","url":"/"}\n)
  end

  test "it is a step of the home's format", %{home: home} do
    person(home, "p1", "Pat")
    log(home, "a1", [~s({"by":"Pat","k":"in","n":1})])

    assert Loopyard.Format.upgrade(home) == :ok
    assert Jason.decode!(hd(read_log(home, "a1")))["by"] == "p1"
  end
end
