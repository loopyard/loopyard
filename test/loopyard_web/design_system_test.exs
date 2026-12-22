defmodule LoopyardWeb.DesignSystemTest do
  # The rules of the type, held by the build rather than by review (see
  # .claude/skills/ui-build): six sizes, three weights, one breakpoint, and
  # mono only through `.literal`, the voice of machine text.
  use ExUnit.Case, async: true

  @sources Path.wildcard("lib/loopyard_web/**/*.{ex,heex}")

  test "the fade leaves the conversation unmasked and lets touches through" do
    css = File.read!("assets/css/app.css")
    refute css =~ ~r/#conversation\s*\{[^}]*\bmask(?:-image)?:/
    assert css =~ ~r/#conversation \+ div::before\s*\{[^}]*pointer-events-none/
  end

  test "a landscape phone keeps the inline copies of native panes hidden" do
    css = File.read!("assets/css/app.css")

    for pane <- ["sidebar", "inspector"] do
      selector = "html:is(.shell-panes, .shell-native) [data-shell-#{pane}][data-shell-pane]"
      assert css =~ ~r/#{Regex.escape(selector)}[^{]*\{[^}]*display:\s*none\s*!important/
    end
  end

  test "an inspector value without a chart can use the full row" do
    import Phoenix.LiveViewTest
    alias LoopyardWeb.UI.Panel

    html = render_component(&Panel.panel_stat/1, label: "API estimate", figure: "≈$120 (partial)")
    assert html =~ "API estimate"
    assert html =~ "≈$120 (partial)"
    refute html =~ "truncate"
    assert render_component(&Panel.panel_stat/1, label: "Disk", used: 0.6) =~ "grid-cols-subgrid"
  end

  test "only the root scale assigns pixel values to type tokens" do
    css = File.read!("assets/css/app.css")
    outside_scale = String.replace(css, ~r/:root\s*\{[^}]*\}/, "")
    refute outside_scale =~ ~r/--t-[a-z-]+:\s*[0-9]+px/
  end

  test "the resource menu names the scope of an estimate and keeps unpriced tokens visible" do
    import Phoenix.LiveViewTest

    menu = fn spent ->
      inference = %{name: "Example", efforts: [], controls: [], draining: false}
      agent = %{model: nil, effort: nil, account_id: nil, inference: inference}

      render_component(&LoopyardWeb.Models.model_picker/1,
        agent: agent,
        models: [],
        model_now: nil,
        effort_now: nil,
        spent: spent
      )
    end

    now = Loopyard.now()
    unknown = %{at: now, tokens: 12, usd: 0, price: :unknown}
    reported = %{at: now - 1_000, tokens: 25, usd: 1.25, price: :reported}
    partial = menu.([unknown, reported])
    assert partial =~ "This agent · Last 24 hours"
    assert partial =~ "Tokens by hour over the last 24 hours"
    assert partial =~ "37 tokens"
    assert partial =~ "≈$1.25 (partial)"
    assert menu.([unknown]) =~ "12 tokens"
    refute menu.([unknown]) =~ "$"
    refute menu.([%{reported | at: now - 86_401_000}]) =~ "data-agent-usage"
  end

  # One approach to a control's height, everywhere: the text's height under
  # a pointer, a finger's (`coarse:min-h-11`) on a touch screen. Never by
  # width: a narrow pane on a Mac is still a Mac, and its buttons were 44px
  # tall there. And no page overriding a button's height: a button is
  # `button/1` or `button_class/1`, regular or `small`.
  test "a control's height follows the pointer, never the width, and is never overridden" do
    for path <- @sources, source = File.read!(path) do
      refute source =~ ~r/\bmd:!?min-h-\d/, "#{path}: a height set by width"

      unless path == "lib/loopyard_web/components/ui.ex" do
        refute source =~ ~r/!min-h-/, "#{path}: a button's height overridden"
      end
    end
  end

  test "the wordmark is the name, Loopyard, never lowercased" do
    import Phoenix.LiveViewTest
    html = render_component(&Brand.logo/1, %{})
    assert html =~ ">Loopyard<"
    refute html =~ "lowercase"
  end

  test "a column's small button is a row's height, still a finger's place to press" do
    import Phoenix.LiveViewTest

    html =
      render_component(&LoopyardWeb.UI.button/1,
        small: true,
        inner_block: [%{inner_block: fn _, _ -> "Stop" end}]
      )

    assert html =~ "!min-h-8"
    assert html =~ "tap-target"
  end

  test "new agent and a live session offer the same provider choices and limits" do
    import Phoenix.LiveViewTest

    # Five of their own names: versions of one would show only its newest.
    options =
      for {name, i} <- Enum.with_index(~w(Alder Birch Cedar Dogwood Elm), 1) do
        %{value: "engine-#{i}", title: name, limit: if(i == 4, do: "At limit")}
      end

    render = fn name ->
      render_component(&LoopyardWeb.Models.model_grid/1,
        id: "models",
        label: "Model",
        name: name,
        value: "engine-3",
        options: options,
        token: "current"
      )
      |> LazyHTML.from_fragment()
    end

    form = render.("agent[model]")
    menu = render.(nil)

    for {grid, selector} <- [{form, "label"}, {menu, "button[role=menuitemradio]"}] do
      labels = grid |> LazyHTML.query(selector) |> Enum.map(&String.trim(LazyHTML.text(&1)))
      assert length(labels) == 5
      for {option, text} <- Enum.zip(options, labels), do: assert(text =~ option.title)
      assert Enum.at(labels, 3) =~ "At limit"
    end

    assert LazyHTML.attribute(LazyHTML.query(form, "input[checked]"), "value") == ["engine-3"]
    assert LazyHTML.attribute(LazyHTML.query(form, "input[disabled]"), "value") == ["engine-4"]
    assert LazyHTML.text(LazyHTML.query(menu, "[aria-checked=true]")) =~ "Cedar"
    assert LazyHTML.text(LazyHTML.query(menu, "button[disabled]")) =~ "Dogwood"
  end

  test "sidebar rows retain a compact two-line tap target" do
    import Phoenix.LiveViewTest

    html =
      render_component(&LoopyardWeb.UI.Rail.agent_row/1,
        agent: %{id: "a", name: "Atlas"},
        status: %{phase: :ready}
      )

    assert html =~ "min-h-11"
    assert html =~ "py-minor"
    assert html =~ "leading-4"
  end

  @rules [
    # Medium is for a name in a list, a tad heavier than the line under it
    # (Brad, 2026-12-10); semibold for what is chosen or a heading.
    {~r/\bfont-(thin|extralight|light|normal|bold|extrabold|black)\b/,
     "three weights only: regular (no class), font-medium and font-semibold"},
    {~r/\btext-(xs|sm|base|lg|[2-9]?xl)\b/,
     "a raw size: use text-meta, text-body, text-lead, text-title, text-hero or text-display"},
    {~r/\btext-\[[\d.]+(px|rem|em)\]/, "a raw size in brackets: use one of the six tokens"},
    {~r/\b(sm|md|lg|xl|2xl|wide):text-(meta|body|lead|title|hero|display)\b/,
     "a responsive size flip: the scale shifts at one breakpoint, an element does not"},
    {~r/\bfont-mono\b/, "mono written by hand: machine text takes the `literal` class"},
    # Five spaces (app.css, ui-rhythm): minor, near, mid, major, apart. A
    # number is a sixth. 0 and px are no space and a hairline; pl-9 is the
    # one indent that lines text up under the icon of the row above.
    {~r/(?<![\w\-\[.])(?:[\w\-\[\]&]+:)*-?(?:p|pt|pb|py|px|pl|pr|m|mt|mb|my|mx|ml|mr|gap|gap-x|gap-y|space-y|space-x)-(?!0\b|px\b|9\b)\d/,
     "a space by number: use minor, near, mid, major or apart"}
  ]

  # A link to a record (an agent, an account, a machine, a port, a device, a
  # person) says it is pushed. The app pushes a link with no word only when
  # it leads beneath the page it is on, so one from another place (Agents to
  # a machine, a machine to its account) took that page's screen instead,
  # and back skipped it (2026-12-14). Said on every one, nothing depends on
  # where the link happens to be.
  test "a link to a record is pushed in the app" do
    record =
      ~r/<\.link\b[^>]*?navigate=\{~p"\/(agents|accounts|machines|ports|devices|people)\/#\{[^>]*?>/s

    missing =
      for path <- @sources,
          # A step's page links back to its place in the conversation: not a drill.
          not String.ends_with?(path, "item_live.ex"),
          [tag | _] <- Regex.scan(record, File.read!(path)),
          not String.contains?(tag, "data-shell="),
          do: {path, tag |> String.split("\n") |> Enum.take(3) |> Enum.join(" ")}

    assert missing == []
  end

  # A single-line label ends in an ellipsis: it never wraps, pushes what is
  # at the end of its row away, or widens the page. The shared components
  # hold it, so no page has to.
  describe "a long label is cut short" do
    import Phoenix.LiveViewTest

    @long String.duplicate("Acme Corporation Engineering ", 4)

    test "a group's heading" do
      html = render_component(&LoopyardWeb.UI.group_label/1, label: @long)
      assert html =~ ~r/<h2 class="[^"]*\btruncate\b/
    end

    test "a tile's lines" do
      html =
        render_component(&LoopyardWeb.UI.Display.agent_tile/1,
          id: "t",
          to: "/agents/a",
          name: @long,
          status: %{state: :idle, at: nil},
          folder: "~/code",
          account: @long
        )

      assert html =~ ~r/<p class="[^"]*\btruncate\b[^"]*">\s*Acme/
    end

    test "a pick's cards may shrink, so a long name does not widen the page" do
      html =
        render_component(&LoopyardWeb.UI.pick/1,
          label: "Account",
          name: "account",
          options: [%{value: "a", title: @long, line: "62% of the week"}]
        )

      assert html =~ ~r/class="grid grid-cols-1\b/
      assert html =~ ~r/<label class="[^"]*\bmin-w-0\b/
      assert html =~ ~r/<span class="[^"]*\bmin-w-0 flex-1 truncate\b[^"]*">#{@long}/
    end
  end

  # The frames are one module (`UI.Frame`): only it knows of columns, panes
  # and the app's bar, so a fix to one is a fix to every page. A page fills a
  # frame; it never draws one.
  describe "the frame is drawn in one place" do
    @frame "lib/loopyard_web/components/ui/frame.ex"

    for {pattern, what} <- [
          {~r/data-shell-chrome="header"/, "a bar of its own"},
          {~r/data-shell-(pane|sidebar|inspector)\b/, "a column of its own"}
        ] do
      test "no page draws #{what}" do
        offences =
          for file <- @sources,
              file != @frame,
              {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
              Regex.match?(unquote(Macro.escape(pattern)), line),
              not String.starts_with?(String.trim(line), ["#", "<%!--"]),
              do: "#{file}:#{n}: #{String.trim(line)}"

        assert offences == [],
               "use UI.Frame (shell, focus, sheet):\n" <> Enum.join(offences, "\n")
      end
    end
  end

  # What a page is to the app (its window's name, the flow it is a page of)
  # is its frame's to say. Written by hand in a page it was said four ways
  # and forgotten in two.
  test "only a frame says what a page is to the app" do
    offences =
      for file <- @sources,
          file != "lib/loopyard_web/components/ui/frame.ex",
          # The page before sign-in is a controller's, with no frame yet.
          not String.ends_with?(file, "hello_html.ex"),
          {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          Regex.match?(~r/name="shell:|data-shell-present=/, line),
          not String.starts_with?(String.trim(line), ["#", "<%!--"]),
          do: "#{file}:#{n}: #{String.trim(line)}"

    assert offences == [],
           "use UI.Frame (window, focus, sheet, pane):\n" <> Enum.join(offences, "\n")
  end

  # A page that stands by itself (`window`) is finished with
  # `LoopyardWeb.Shell.done/2`, never by going somewhere: "go to /" is right
  # in a tab and turned a settings window into a second main window.
  test "a page in a window of its own never navigates away when it is finished" do
    offences =
      for file <- @sources,
          source = File.read!(file),
          String.contains?(source, "<.window"),
          {line, n} <- source |> String.split("\n") |> Enum.with_index(1),
          Regex.match?(~r/push_navigate\(socket\b/, line),
          do: "#{file}:#{n}: #{String.trim(line)}"

    assert offences == [], "use LoopyardWeb.Shell.done/2:\n" <> Enum.join(offences, "\n")
  end

  # Drawn for the app or for a browser: one name, `@app`.
  test "the app has one name in a page" do
    offences =
      for file <- @sources,
          {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          Regex.match?(
            ~r/@app\?|@in_app\b|\bapp\?: |\bin_app: |\bshell: LoopyardWeb\.Shell\.app\?/,
            line
          ),
          do: "#{file}:#{n}: #{String.trim(line)}"

    assert offences == [], Enum.join(offences, "\n")
  end

  # A tone is one of five (`Look.tone_class`); any other falls to quiet, and
  # once a link asked for one that never was and looked wrong for weeks.
  test "every tone asked for is one there is" do
    tones = ~w(live ask good warn bad)

    offences =
      for file <- @sources,
          {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          [_, tone] <- Regex.scan(~r/(?:tone_class|lamp_class)\(:(\w+)\)/, line),
          tone not in tones,
          do: "#{file}:#{n}: :#{tone}"

    assert offences == [], Enum.join(offences, "\n")
  end

  test "quota bars, rings and labels warn about limits and distinguish sign-in failures" do
    alias LoopyardWeb.UI.{Graph, Look, Words}

    for used <- [0.9, 1, 1.1] do
      assert Look.window_alarm(%{used: used}) == :warn
      assert Graph.limit_color("five_hour", used) =~ "bg-brand-amber"
      assert Graph.limit_color("seven_day", used, :stroke) =~ "stroke-brand-amber"
    end

    assert Look.quota_tone(nil) == nil
    assert Look.quota_tone(0.89) == nil
    assert {_, :warn} = Words.account_state(:out)
    assert {_, :bad} = Words.account_state(:refused)
  end

  test "live pages use the shared icon library" do
    for file <- Path.wildcard("lib/loopyard_web/live/*.ex") do
      refute File.read!(file) =~ "<svg", "#{file} draws a sign. Use line_icon."
    end
  end

  test "list links keep the native record route, including linked cells" do
    import Phoenix.LiveViewTest
    alias LoopyardWeb.UI.Listing

    for block <- [true, false] do
      html =
        render_component(&Listing.listing_link/1,
          navigate: "/people/me",
          block: block,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Pat" end}]
        )

      assert html =~ ~s(data-shell="push")
      assert html =~ ~s(href="/people/me")
      assert html =~ "Pat"
    end
  end

  test "component styles consume the shared brand palette" do
    css = File.read!("assets/css/app.css")
    palette = File.read!("packages/brand/tailwind.preset.js")

    for [value] <- Regex.scan(~r/#[0-9a-f]{6}\b/i, palette) do
      refute String.contains?(css, value), "Use the brand theme token for #{value}"
    end
  end

  test "the sources exist" do
    assert length(@sources) > 10
  end

  @styled_sources @sources ++ Path.wildcard("assets/js/**/*.js")

  for {pattern, why} <- @rules do
    test "no source breaks the rule: #{why}" do
      offences =
        for file <- @styled_sources,
            {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
            Regex.match?(unquote(Macro.escape(pattern)), line),
            do: "#{file}:#{n}: #{String.trim(line)}"

      assert offences == [], unquote(why) <> "\n" <> Enum.join(offences, "\n")
    end
  end
end
