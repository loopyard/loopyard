defmodule LoopyardWeb.OtherWaysInReviewFableTest do
  # Red tests from a security review of the ways in other than sign-in.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest

  alias Loopyard.{Links, Machines}

  @endpoint LoopyardWeb.Endpoint

  test "a runner's join does not spend a link of another kind" do
    code = Links.mint("person", %{}, 60_000)
    on_exit(fn -> Links.cancel(code) end)

    assert post(build_conn(), "/runner/join", %{"code" => code}).status == 404
    # The invitation is not a runner's to use up.
    assert {:ok, %{"kind" => "person"}} = Links.peek(code)
  end

  test "giving a machine a new token turns away the runner attached with the old one" do
    {:ok, {machine, _token}} =
      Machines.create("review-fable-#{System.unique_integer([:positive])}")

    on_exit(fn -> Machines.remove(machine.id) end)

    me = self()
    runner = spawn(fn -> receive do: (:close -> send(me, :closed)) end)
    :ok = Machines.attach(machine.id, runner, %{}, [])

    {:ok, _} = Machines.rejoin(machine.id)
    assert_receive :closed, 1_000
  end
end
