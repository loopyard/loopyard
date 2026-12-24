defmodule LoopyardWeb.DeployLineTest do
  # What the last deploy did, said on the Machines page and on Home; and
  # that an open page is known to be one, which a deploy mounts again.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Deploy.{Alive, Record}

  @endpoint LoopyardWeb.Endpoint

  setup do
    file = Loopyard.path("deploy.json")
    was = File.read(file)

    on_exit(fn ->
      with {:ok, text} <- was, do: File.write!(file, text), else: (_ -> File.rm(file))
    end)

    File.rm(file)
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "nothing to say, then what a deploy did, as it happens, on both pages", %{conn: conn} do
    {:ok, machines, _} = live(conn, "/machines")
    {:ok, home, _} = live(conn, "/home")
    refute has_element?(machines, "#machines-deploy-line")
    refute has_element?(home, "#home-deploy-line")

    Record.write(%{"how" => "hot", "build" => "two", "migrated" => "ran"})
    line = "Loopyard was updated without a restart. Its migrate step ran."

    eventually(fn -> has_element?(machines, "#machines-deploy-line", line) end, "the line there")
    eventually(fn -> has_element?(home, "#home-deploy-line", line) end, "the line on Home")
  end

  test "gone back from: in the tone of a warning, with why", %{conn: conn} do
    Record.write(%{"how" => "back", "build" => "two", "why" => "/welcome answers 500"})
    {:ok, view, _} = live(conn, "/machines")

    assert view |> element("#machines-deploy-line") |> render() =~
             "An update was undone: /welcome answers 500. The version before it runs."
  end

  test "an open page is a page, not a process of its module", %{conn: conn} do
    {:ok, view, _} = live(conn, "/machines")
    assert view.pid in Alive.pages()
    refute Map.has_key?(Alive.processes(), LoopyardWeb.MachinesLive)
  end
end
