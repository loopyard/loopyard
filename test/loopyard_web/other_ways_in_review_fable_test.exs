defmodule LoopyardWeb.OtherWaysInReviewFableTest do
  # Red tests from a security review of the ways in other than sign-in.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest

  alias Loopyard.{Links, Machines}

  @endpoint LoopyardWeb.Endpoint

  test "a runner's join does not spend a link of another kind" do
    code = Links.mint("person", %{}, 60_000)
    on_exit(fn -> Links.cancel(code) end)

    certificate = Base.encode64(machine_key().certificate)

    assert post(build_conn(), "/machines/join/#{code}", %{
             "name" => "a machine",
             "certificate" => certificate
           }).status == 404

    assert get(build_conn(), "https://www.example.com/machines/join/#{code}").status == 404
    # The invitation is not a runner's to use up.
    assert {:ok, %{"kind" => "person"}} = Links.peek(code)
  end

  test "joining a machine again with a new key turns away the runner attached with the old one" do
    {machine, _link} = joined("review-fable-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    me = self()
    runner = spawn(fn -> receive do: (:close -> send(me, :closed)) end)
    :ok = Machines.attach(machine.id, runner, %{}, [], :direct)

    code = Machines.invite(machine.id)
    {:ok, _} = Machines.join(code, "again", machine_key().certificate)
    assert_receive :closed, 1_000
  end
end
