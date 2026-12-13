# UI reconciliation

Take the interface apart and put it back as one set of parts, so the screens
look the same afterwards and a bug fixed once is fixed everywhere it shows.

## The shape

Loopyard has three columns: the agents (left), the page (middle), the details
of what the page is about (right). In the app the operating system owns the
columns: each is its own web view in a native split (`data-shell-pane`), and
the bar over the middle is native (`data-shell-chrome`). In a browser the page
supplies the same three columns itself, responsive from a phone to a desktop.

So every component is one of two kinds:

- **Frame parts** know about columns, bars, sheets and panes. They live in
  `LoopyardWeb.Frame` and nowhere else. They mark what the app takes over
  (`data-shell-*`) and draw the browser's version of it.
- **Content parts** know nothing of where they are drawn. A row is a row in
  the left column, the middle, a sheet or a pane.

A page picks one frame (`shell`, `focus`, `sheet`, `Flow.page`) and fills it
with content parts.

## What the surveys found

Frames

- The phone bar is drawn twice, differently (shell: text ‹, `md:hidden`;
  focus: `line_icon :back`, `data-shell-item="back"`).
- Two right columns (shell: `xl:w-96`, no inspector markers; focus: `w-80`,
  `data-shell-inspector`, `side-flip`).
- `shell` ignores `panes`, so the app starts a second agent list LiveView.
- `RailPageLive` copies the rail's markup; RailLive's `pane` is always false.
- Sheets are hand-rolled in attach, model, agent account and hello; the
  shared `sheet_head` is unused.

Content

- 12 components never called, 4 more only from tests (dead weeks, rings,
  pools, `account_card`, `aural_link`, `sheet_head`).
- Four ring drawings, seven tone-threshold helpers, a dozen row shapes with
  tap heights of 7, 9, 10, 11 and 14.
- Pages hand-roll what exists: icon links with `href`/`patch`, sections,
  empty states, segmented controls, inputs.
- `tone_class(:link)` has no clause (agent_live), so those links are grey.

## Phases

Each phase: tests green, screenshots matched against the baseline, commit,
deploy.

1. **Frames.** One `Frame` module: one bar, one right column, one rail used
   by `shell`, `focus` and `RailPageLive`, `panes` respected everywhere, a
   `sheet` frame for the hand-rolled sheets.
2. **Controls.** `icon_link` takes `navigate`/`patch`/`href`; `round_button`
   over `round_class`; one popover menu; `line_icon` for every inline SVG.
3. **Families.** One row (`Display.row`), one tile, one section head (with an
   action slot), one empty state, one ring, one tone helper. Delete the dead.
4. **Agent page.** One `about` call, the composer in its own module, model
   helpers in one place.
5. **Guard rails.** Design-system tests: `data-shell-chrome`, `data-shell-pane`
   and `data-shell-inspector` appear only in `Frame`; no inline `<svg` in live
   views; no `tone_class` atom without a clause.
