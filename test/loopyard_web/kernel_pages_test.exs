defmodule LoopyardWeb.KernelPagesTest do
  # A machine's software in one quiet line (`LoopyardWeb.SoftwareLine`), on
  # its page and in the Machines list, from what its kernel said
  # (`Loopyard.Kernels`), set here as a kernel would say it. The program's
  # own replacement, in the same line, is `MachineUpdatePageTest`; the
  # kernel link itself is `Loopyard.KernelLinkTest`.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Kernels

  @endpoint LoopyardWeb.Endpoint

  @bundle String.duplicate("a1", 32)
  @before String.duplicate("b2", 32)
  @about %{
    "build" => "0123456789abcdef",
    "otp" => "28",
    "erts" => "16.0",
    "elixir" => "1.20.2",
    "arch" => "aarch64-apple-darwin",
    "os" => "darwin"
  }

  setup ctx do
    # The kernel's connection: a process the page's state watches.
    link = spawn(fn -> Process.sleep(:infinity) end)
    on_exit(fn -> Process.exit(link, :kill) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn()), kernel: link, id: ctx.machine.id}
  end

  defp said(ctx, running, state, steps) do
    Kernels.checked_in(ctx.id, ctx.kernel, :direct, @about, running, state)
    for step <- steps, do: Kernels.progress(ctx.id, step)
    :sys.get_state(Kernels)
  end

  defp line(page, ctx, where) do
    selector = if where == :page, do: "#machine-update", else: "#machine-software-#{ctx.id}"
    page |> element(selector) |> render()
  end

  defp both(ctx) do
    {:ok, page, _} = live(ctx.conn, ~p"/machines/#{ctx.id}/software")
    {:ok, list, _} = live(ctx.conn, ~p"/machines")
    [page: page, list: list]
  end

  # Each state, in words, on both pages; amber only when it went back or
  # would not take a bundle.
  @states [
    {"checked in", nil, :first_boot, [], "Checked in", false},
    {"getting it", nil, :first_boot, [{:fetching, @bundle, 3, 12}],
     "Getting the software, 3 of 12", false},
    {"loading", nil, :first_boot, [{:loading, @bundle}], "Loading", false},
    {"on trial", nil, :first_boot, [{:trial, @bundle}], "Trying a1a1a1a1", false},
    # At rest and linked: the same words as a machine with no kernel; which
    # software is the quiet line under it.
    {"running", @bundle, :good, [], "Up to date", false},
    {"went back", @before, {:rolled_back, @bundle, "its entry raised: no such module"}, [],
     "Went back from a1a1a1a1 to b2b2b2b2: its entry raised: no such module", true},
    {"refused", @before, :good,
     [{:refused, @bundle, :wrong_runtime, "it was built for OTP 27, and this is OTP 28"}],
     "Did not take a1a1a1a1: it was built for OTP 27, and this is OTP 28", true}
  ]

  for {what, running, state, steps, words, warn} <- @states do
    @tag running: running, state: state, steps: steps, words: words, warn: warn
    test "#{what}", ctx do
      said(ctx, ctx.running, ctx.state, ctx.steps)

      for {where, page} <- both(ctx) do
        html = line(page, ctx, where)
        assert html =~ ctx.words, "#{where}: #{html}"
        if where == :page, do: assert(html =~ "Kernel 01234567")
        assert html =~ "text-brand-amber" == ctx.warn, "#{where}: tone"
      end
    end
  end

  test "Software is a place of its own: each machine, and which of each layer it runs", ctx do
    said(ctx, @bundle, :good, [])
    {:ok, all, _} = live(ctx.conn, ~p"/software")
    assert has_element?(all, ~s|nav[aria-label="Home"] a[aria-current="page"]|, "Software")
    row = "#software-machine-#{ctx.id}"
    assert has_element?(all, ~s|#{row} a[href="/machines/#{ctx.id}"]|)
    assert has_element?(all, ~s|#{row} a[href="/machines/#{ctx.id}/software"]|)
    assert has_element?(all, row, "01234567")
    # Not this server's stack: the one name the machine has for the two.
    assert has_element?(all, row, "a1a1a1a1")

    {:ok, one, _} = live(ctx.conn, ~p"/machines/#{ctx.id}")
    assert has_element?(one, "#to-machine-software", "Kernel 01234567 · Runner a1a1a1a1")

    # Where it was leads there.
    assert {:error, {_, %{to: "/software"}}} = live(ctx.conn, "/machines/software")
  end

  test "this server's own layers are each told apart", ctx do
    bundle = %{hash: @bundle, layers: [%{hash: @before}, %{hash: String.duplicate("c3", 32)}]}
    m = %{attached: true, facts: %{}}
    kernel = %{about: @about, running: @bundle}

    assert ["01234567", "b2b2b2b2", "c3c3c3c3"] =
             LoopyardWeb.Layers.of(m, kernel, bundle, ctx.id) |> Enum.map(& &1.version)

    # A runner that is its whole program, with no kernel: its build.
    m = %{attached: true, facts: %{"build" => "20261229-225627-c766beaf"}}

    assert [nil, nil, "c766beaf"] =
             LoopyardWeb.Layers.of(m, nil, bundle, ctx.id) |> Enum.map(& &1.version)
  end

  test "the line follows the kernel live, and says when it is not heard from", ctx do
    said(ctx, nil, :first_boot, [])
    {:ok, page, _} = live(ctx.conn, ~p"/machines/#{ctx.id}/software")
    assert line(page, ctx, :page) =~ "Checked in"

    Kernels.progress(ctx.id, {:fetching, @bundle, 7, 12})
    eventually(fn -> line(page, ctx, :page) =~ "7 of 12" end, "the step, live")

    Process.exit(ctx.kernel, :kill)

    eventually(
      fn -> line(page, ctx, :page) =~ "Waiting to hear from #{LoopyardWeb.Flow.name()}" end,
      "the kernel away"
    )
  end

  test "a bundle this server serves is named", ctx do
    dir = Path.join(System.tmp_dir!(), "kernel-pages-#{System.unique_integer([:positive])}")
    lib = &List.to_string(:code.lib_dir(&1))
    cut = Loopyard.Bundle.cut(lib, dir, name: "2.0.7", apps: [:hpax], start: [])
    Application.put_env(:loopyard, :bundle, dir)

    on_exit(fn ->
      Application.delete_env(:loopyard, :bundle)
      File.rm_rf!(dir)
    end)

    said(ctx, cut.hash, :good, [])
    [page: page, list: list] = both(ctx)
    assert line(page, ctx, :page) =~ "Up to date"
    assert line(page, ctx, :page) =~ "software 2.0.7 (#{binary_part(cut.hash, 0, 8)})"
    refute line(page, ctx, :page) =~ "Running 2.0.7"
    assert line(list, ctx, :list) =~ "Up to date"
  end

  test "a machine with no kernel, linked and with nothing waiting for it, is up to date", ctx do
    [page: page, list: list] = both(ctx)
    assert line(page, ctx, :page) =~ "Up to date"
    assert line(list, ctx, :list) =~ "Up to date"
    refute has_element?(page, "#machine-update-action")
  end

  # A forwarded port of a machine whose runner cannot carry ports sends
  # people to its page (`Loopyard.Ports`): the line there says what it
  # needs when nothing is bringing it up to date (a runner from before
  # builds were taken over the link, which says no build).
  test "a runner without streams, offered nothing, is told to be set up again", ctx do
    registrar = Tether.Listener.name(Loopyard.RunnerLink.network(), :registrar)
    :sys.replace_state(registrar, &put_in(&1.peer.revisions, [5]))
    on_exit(fn -> :sys.replace_state(registrar, &put_in(&1.peer.revisions, nil)) end)

    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.id) end)
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.id) end, "attaching on revision 5")
    assert Machines.facts(ctx.id)["streams"] == false

    [page: page, list: list] = both(ctx)

    assert line(page, ctx, :page) =~
             "runs an older Loopyard, so its agents&#39; ports cannot open"

    assert line(page, ctx, :page) =~ "Set up again"
    assert line(list, ctx, :list) =~ "runs an older Loopyard"
    # The command is on its settings, a press away.
    assert has_element?(page, ~s|#to-set-up-again[href="/machines/#{ctx.id}/settings"]|)
    {:ok, settings, _} = live(ctx.conn, ~p"/machines/#{ctx.id}/settings")
    assert has_element?(settings, "#set-up-again button", "Show the command")
  end

  test "waiting for its agents: one Update to press", ctx do
    said(ctx, @before, :good, [{:waiting, @bundle}])
    [page: page, list: _] = both(ctx)
    assert line(page, ctx, :page) =~ "is ready, waiting for its agents to finish"
    button = page |> element("#machine-update-action") |> render()
    assert button =~ "Update"
    refute button =~ "Update now"
  end

  test "waiting says what would be cut, as the machine says it", ctx do
    said(ctx, @before, :good, [
      {:waiting, @bundle},
      {:waiting, @bundle, "2 agents would be cut off"}
    ])

    [page: page, list: list] = both(ctx)
    assert line(page, ctx, :page) =~ "is ready, waiting: 2 agents would be cut off"
    assert line(list, ctx, :list) =~ "waiting: 2 agents would be cut off"
    assert has_element?(page, "#machine-update-action")
  end

  test "a kernel link that is not up says why, as the machine says it over its other link", ctx do
    said(ctx, @before, :good, [])
    Process.exit(ctx.kernel, :kill)
    eventually(fn -> not Kernels.get(ctx.id).connected end)
    why = "10.0.0.5:4042: no answer; the relay: what answered is not studio.local"

    Machines.vitals(ctx.id, %{
      "procs" => [],
      "software" => %{"stack" => nil, "link" => %{"up" => false, "why" => why}}
    })

    eventually(fn ->
      page = elem(live(ctx.conn, ~p"/machines/#{ctx.id}/software"), 1)
      line(page, ctx, :page) =~ "Waiting to hear from #{LoopyardWeb.Flow.name()} (#{why})"
    end)

    # Its link is one of the layers: a new one is tried with no link up.
    Machines.vitals(ctx.id, %{
      "procs" => [],
      "software" => %{
        "stack" => %{"what" => "trying", "stack" => @bundle, "name" => "2.0.9", "why" => nil},
        "link" => %{"up" => false, "why" => why}
      }
    })

    eventually(fn ->
      page = elem(live(ctx.conn, ~p"/machines/#{ctx.id}/software"), 1)
      line(page, ctx, :page) =~ "Trying 2.0.9 (a1a1a1a1)"
    end)
  end

  test "what happened lately is under the line: tried, changed on disk, put back, gone back from",
       ctx do
    said(ctx, @before, :good, [])
    {:ok, page, _} = live(ctx.conn, ~p"/machines/#{ctx.id}/software")
    refute has_element?(page, "#machine-update-history")

    said(ctx, @before, :good, [
      {:migrated, @bundle, "runner 1 to 2"},
      {:trial, @bundle},
      {:undone, @bundle, "runner 1"},
      {:rolled_back, @bundle, @before, "it stopped"},
      {:state, "runner 1"},
      # Offered it again, the machine says no again: the same news.
      {:refused, @bundle, :already_failed, "it stopped"}
    ])

    {:ok, page, _} = live(ctx.conn, ~p"/machines/#{ctx.id}/software")
    html = page |> element("#machine-update-history") |> render()

    order =
      for words <- [
            "Went back from a1a1a1a1 to b2b2b2b2: it stopped, just now",
            "Put back what a1a1a1a1 changed on its disk: runner 1",
            "Tried a1a1a1a1",
            "Changed what is on its disk for a1a1a1a1: runner 1 to 2"
          ],
          do: html |> :binary.match(words) |> elem(0)

    assert order == Enum.sort(order)
    refute html =~ "Did not take"
    assert line(page, ctx, :page) =~ "Went back from a1a1a1a1 to b2b2b2b2: it stopped"
    refute line(page, ctx, :page) =~ "format of what it keeps"
    Kernels.progress(ctx.id, {:state, "runner 2"})

    eventually(fn ->
      line(page, ctx, :page) =~ "format of what it keeps: runner 2"
    end)
  end

  test "a switch its agents run on through says so, and only then", ctx do
    said(ctx, @before, :good, [{:trial, @bundle}])
    row = &%{"id" => &1, "os_pid" => 1, "kept" => true}
    Machines.vitals(ctx.id, %{"procs" => [row.("a"), row.("b")]})

    eventually(fn ->
      line(elem(live(ctx.conn, ~p"/machines/#{ctx.id}/software"), 1), ctx, :page) =~
        "Trying a1a1a1a1, its 2 agents kept running"
    end)

    Kernels.progress(ctx.id, {:good, @bundle})
    {:ok, page, _} = live(ctx.conn, ~p"/machines/#{ctx.id}/software")
    assert line(page, ctx, :page) =~ "Up to date"
    assert line(page, ctx, :page) =~ "software a1a1a1a1"
    refute line(page, ctx, :page) =~ "kept running"
  end

  test "went back: one Try again", ctx do
    said(ctx, @before, {:rolled_back, @bundle, "it did not start"}, [])
    [page: page, list: _] = both(ctx)
    assert page |> element("#machine-update-action") |> render() =~ "Try again"
  end
end
