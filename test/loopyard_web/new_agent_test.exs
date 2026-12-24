defmodule LoopyardWeb.NewAgentTest do
  use Loopyard.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn()), here: Machines.local()}
  end

  test "recents, roots and late folder selections belong to their machine", ctx do
    here = ctx.here.id
    away = ctx.machine.id
    agent(ctx, %{"machine_id" => here, "folder" => "~/Projects/Storefront"})
    agent(ctx, %{"machine_id" => here, "folder" => "~/Projects/Storefront"})
    agent(ctx, %{"folder" => "/build/tmp/old"})
    agent(ctx, %{"folder" => "/build/code/Reports"})

    Loopyard.Store.put(%{Machines.get(away) | home: "/build", roots: ["/build/code"]})
    {:ok, view, _} = live(ctx.conn, "/agents/new?machine=#{here}")

    assert view |> element("#new-agent [aria-label='Recent folders'] button") |> render() =~
             "Storefront"

    view |> element("#new-agent button", "Storefront") |> render_click()
    assert has_element?(view, ~s(input[value="~/Projects/Storefront/"]))
    refute has_element?(view, "#found-pop")

    render_change(view, "change", %{
      "_target" => ["agent", "machine_id"],
      "agent" => %{"machine_id" => away, "folder" => "~/Projects/Storefront/"}
    })

    render_click(view, "folder", %{"machine" => here, "path" => "/late"})
    assert has_element?(view, ~s(input[name="agent[folder]"][value="~/code/"]))
    assert has_element?(view, ~s(input[name="folder_machine"][value="#{away}"]))

    stale = %{
      "agent" => %{"machine_id" => away, "folder" => "~/Projects/Storefront/"},
      "folder_machine" => here
    }

    assert render_submit(view, "create", stale) =~ "Check the folder"
    assert has_element?(view, ~s(input[name="agent[folder]"][value="~/code/"]))
    assert has_element?(view, "#far-note")
    refute has_element?(view, "[aria-label='Recent folders'] button", "Storefront")
    refute has_element?(view, "[aria-label='Recent folders'] button", ~r/\bold\b/)
    view |> element("#new-agent button", "Reports") |> render_click()
    assert has_element?(view, ~s(input[name="agent[folder]"][value="~/code/Reports/"]))
  end

  @tag :tmp_dir
  test "clearing the folder sticks and invalid paths cannot silently create agents", ctx do
    {:ok, view, _} = live(ctx.conn, "/agents/new?machine=#{ctx.here.id}")
    file = Path.join(ctx.tmp_dir, "notes.txt")
    File.write!(file, "example")
    ids = Enum.map(Agents.list(), & &1.id)
    view |> form("#new-agent", agent: %{folder: ""}) |> render_change()
    view |> form("#new-agent", agent: %{account_id: ctx.b.id}) |> render_change()
    assert has_element?(view, ~s(input[name="agent[folder]"][value=""]))

    for {path, reason} <- [
          {"", "Choose a folder"},
          {"unfinished search", "from the results"},
          {file, "is a file"},
          {Path.join(file, "new"), "is a file"}
        ] do
      html = view |> form("#new-agent", agent: %{folder: path}) |> render_submit()
      assert html =~ reason
      assert Enum.map(Agents.list(), & &1.id) == ids
    end
  end

  @tag :tmp_dir
  test "a late folder listing cannot overwrite the next path or reopen a closed browser", ctx do
    a = Path.join(ctx.tmp_dir, "a")
    b = Path.join(ctx.tmp_dir, "b")
    File.mkdir_p!(Path.join(a, "first"))
    File.mkdir_p!(Path.join(b, "second"))
    {:ok, view, _} = live(ctx.conn, "/agents/new?machine=#{ctx.here.id}")

    for dir <- [a, b] do
      view |> form("#new-agent", agent: %{folder: dir <> "/"}) |> render_change()
    end

    render_async(view)
    assert has_element?(view, "#found button", "second")
    refute has_element?(view, "#found button", "first")
    # Closing the folder's picker is Done (the hook says so).
    render_click(view, "done", %{})
    view |> form("#new-agent", agent: %{model: "haiku"}) |> render_change()
    render_async(view)
    refute has_element?(view, "#found-pop")
    assert has_element?(view, ~s(input[name="agent[folder]"][value="#{b}/"]))
  end

  test "limited choices are visible and unavailable even for a stale submit", ctx do
    Accounts.model_out(ctx.a.id, "opus", Loopyard.now() + 60_000)
    {:ok, view, _} = live(ctx.conn, "/agents/new")
    view |> form("#new-agent", agent: %{account_id: ctx.a.id}) |> render_change()
    assert has_element?(view, "#new-model input[value=opus][disabled]")
    assert has_element?(view, "#new-model label", "Limit reached")
    assert has_element?(view, "#new-model input[checked]:not([disabled])")

    assert render_submit(view, "create", %{"agent" => %{"model" => "opus"}}) =~
             "model choices changed"
  end

  test "a summary of three lines, each opening a picker with room to choose", ctx do
    here = ctx.here.id

    agent(ctx, %{
      "machine_id" => here,
      "folder" => "~/Projects/Storefront",
      "name" => "storefront-fix"
    })

    {:ok, view, _} = live(ctx.conn, "/agents/new?machine=#{here}")

    for {line, pop} <- [
          machine: "new-machine-pop",
          folder: "new-folder-pop",
          model: "new-model-pop"
        ] do
      assert has_element?(view, "#new-summary #new-#{line}-line[popovertarget=#{pop}]")
      assert has_element?(view, "##{pop}[popover].pop-wide")
    end

    # A machine says who works on it, beside its chip.
    machine = view |> element("#new-machine-#{here}") |> render()
    assert machine =~ "1 agent"
    assert machine =~ ~s(role="img") or machine =~ "Offline"

    # A recent folder says who already works in it, and choosing it shows
    # them in the summary too.
    assert view |> element("[aria-label='Recent folders']") |> render() =~ "storefront-fix"
    view |> element("[aria-label='Recent folders'] button", "Storefront") |> render_click()
    assert view |> element("#new-folder-line") |> render() =~ "Also here: storefront-fix"

    # Each model says what it is for; the summary names the model and account.
    assert view |> element("#new-model") |> render() =~ "everyday"
    line = view |> element("#new-model-line") |> render()
    assert line =~ hd(Accounts.list()).name
    # An account not read yet is not a warning.
    refute line =~ "Not read yet"
  end
end
