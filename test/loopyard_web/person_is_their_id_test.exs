defmodule LoopyardWeb.PersonIsTheirIdTest do
  # A person is the id they were given; the name is only a name. When one
  # person takes a name another has just given up, nothing of the second
  # follows the name: who is here, how they list agents, what they wrote,
  # and the pages told of a rename all stay with the id.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.People
  alias LoopyardWeb.Presence

  @endpoint LoopyardWeb.Endpoint

  defp signed(person) do
    {_device, secret} = People.add_device(person, "Mozilla/5.0 (Macintosh) Safari/605", nil)
    Plug.Test.init_test_session(build_conn(), %{"device" => secret})
  end

  defp here(id), do: Enum.find(Presence.people(), &(&1.id == id))

  test "one person renamed to another's old name stays themself", ctx do
    n = System.unique_integer([:positive])
    {:ok, ana} = People.create("Ana #{n}", "member")
    {:ok, bo} = People.create("Bo #{n}", "member")
    agent = agent(ctx)

    # Bo, while called Bo: lists agents by group and writes to the agent.
    bo_conn = signed(bo)
    {:ok, bo_page, _html} = live(bo_conn, ~p"/agents/#{agent.id}")

    bo_page
    |> find_live_child("rail")
    |> element(~s|button[phx-click="group_by"][phx-value-by="group"]|)
    |> render_click()

    bo_page |> form("#composer", %{text: "written by bo"}) |> render_submit()

    # The queue shows "Waiting" until delivery. The author label belongs
    # to the conversation, so rename only once the message is there.
    eventually(
      fn -> Enum.any?(items(agent.id, :user), &(&1.by == bo.id and not &1.waiting)) end,
      "the message delivered as Bo's, by id"
    )

    # Bo becomes Bea, and Ana takes the name Bo gave up.
    {:ok, _} = People.rename(bo.id, "Bea #{n}")
    {:ok, _} = People.rename(ana.id, "Bo #{n}")

    ana_conn = signed(People.get(ana.id))
    {:ok, ana_page, _html} = live(ana_conn, ~p"/agents/#{agent.id}")

    # Authorship: the message is Bea's, under the name she has now.
    assert has_element?(ana_page, "p.placard", "Bea #{n}")
    refute has_element?(ana_page, "p.placard", "Bo #{n}")

    # Order: Bo's choice stayed with her, not with her old name.
    assert has_element?(
             find_live_child(ana_page, "rail"),
             ~s|#rail-group-group[aria-pressed="false"]|
           )

    {:ok, bea_again, _html} = live(bo_conn, ~p"/agents/#{agent.id}")

    assert has_element?(
             find_live_child(bea_again, "rail"),
             ~s|#rail-group-group[aria-pressed="true"]|
           )

    # Presence: two people, each under the name they have now.
    eventually(fn -> here(ana.id) && here(bo.id) end, "both counted as here")
    assert here(ana.id).name == "Bo #{n}"
    assert here(bo.id).name == "Bea #{n}"
    assert render(find_live_child(ana_page, "rail")) =~ "Bea #{n}"
    refute render(find_live_child(ana_page, "rail")) =~ ~s(<span class="truncate">Bo #{n})

    # Topics: Ana renaming herself reloads her pages, never Bea's, which
    # were opened back when Bea was called by the name Ana has now.
    post(ana_conn, "/hello", %{"name" => "Ana #{n}"})
    assert_redirect(ana_page)
    still_open(bo_page)
    still_open(bea_again)
  end

  test "an author is shown by the name they have now, or as gone" do
    {:ok, cy} = People.create("Cy #{System.unique_integer([:positive])}", "member")
    assert LoopyardWeb.Chat.author(cy.id) == cy.name
    {:ok, _} = People.rename(cy.id, "Cyd #{System.unique_integer([:positive])}")
    assert LoopyardWeb.Chat.author(cy.id) == People.get(cy.id).name
    # A name is no one's id: a name left in an old record names nobody.
    assert LoopyardWeb.Chat.author(People.get(cy.id).name) == "Someone no longer here"
  end

  defp still_open(view) do
    assert render(view) =~ "composer"
  end
end
