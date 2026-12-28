---
name: ui-build
description: Loopyard's rules for building or changing ANY screen — the type scale, component-first composition, Tailwind token policy, sticky/z-index layering, tap targets, DOM budget, and the measure-don't-eyeball verification loop. Load this BEFORE writing markup or Tailwind classes in lib/loopyard_web. Pair with ui-rhythm for spacing/grouping.
---

# Building UI in Loopyard

Every rule here was paid for by a bug that shipped. They are written as rules
because each one was re-broken after being fixed once by hand.

The order that matters: **compose an existing component → if none fits, extract
one → only then write markup.** Almost every defect below traces to
hand-assembling something a component already did.

## 0. Frames, and the parts that fill them

Loopyard is three columns: the agents, the page, the details. In the app the
operating system owns them (each a web view in a native split, the bar
native); in a browser the frame draws them itself, phone to desktop.

- **Only `UI.Frame` draws a frame:** `shell` (a page of places), `focus` (an
  agent or a task), `sheet` (opened over a page), `agents_column`, `bar`,
  `back_link`, `sheet_head`. It alone writes `data-shell-chrome="header"`,
  `data-shell-pane`, `-sidebar` and `-inspector`. A page fills a frame and
  never draws a bar, a column or a sheet head (design_system_test holds it).
- **Content parts know nothing of where they are.** A row, tile, empty state
  or ring is the same in a column, a page, a sheet or a pane.
- **Look for the part first:** `icon_link`/`icon_button` (any sign alone,
  44px), `button`, `row`/`rows`, `tile`, `section` (a label over a part),
  `ruled` (a part set off by a rule: off, remove, subscribe), `empty` (`small`
  in a column, `picture` when illustrated), `fill`, `donut` with `slices`
  (every ring), `line_icon` (every sign: add a new one there, never an inline
  `<svg>` in a page).
- **Colour rules live in `Look`:** `tone_class`, `lamp_class`,
  `exceptional/1`, `window_alarm/1`. A threshold copied into a page drifts.
- **Never pass `assigns` whole into a component call** to save typing
  attributes: it turns off change tracking for everything under it.

What was merged, and why, is in `plans/ui-reconciliation.md`.

### Side columns: one language left and right

The agents column (left) and the details column (right) are the same kind
of thing and are built from the same parts, in the app's panes and in a
browser, phone to desktop. The left is the reference. Anything new in
either column takes its parts from `LoopyardWeb.UI.Panel`, `Look` and `Graph`:

- **Head:** `column_head` with a `:mark` (the agent's `Rail.agent_mark`, or a
  `line_icon` for a machine), the title in `text-title`, and one `:sub` line in
  `text-meta`. Each view has its own head: the agent on Inference and Agent,
  and the machine (a link to its page) on Machine.
- **Under the head:** what it costs over a day, as `Graph.spark` in the left
  column's look (vivid and live while working, otherwise still), then one meta line.
- **Groups:** `panel_group`, whose heading is the label voice
  (`text-meta font-semibold` quiet), separated by `pt-major`. Rows inside sit tight.
- **Rows:** `panel_fact` / `panel_stat`, with the label left and the value
  right. Something that changes is a row that opens a `panel_popover` menu of
  `menu_choice` (`popover=`) or goes somewhere (`navigate=`). Never a native
  `<select>`, and never an input sitting in a row (a name changes in place in
  the head, via `edit_in_place`).
- **Lists of things** (background commands, sub-agents, dev servers):
  `panel_item` rows inside a `panel_group`. Each row has a small sign of its
  kind, the name in body ink, an optional quiet `detail`, and the sign of
  what a press does (`:page` ›, `:window` ↗, or a `popover` ⌄). A thing's
  actions (open, open in browser, copy link) live in its `panel_popover`
  menu as `menu_item` rows, never as buttons and sentences under the row.
  Use one row height and one inset, with nothing between rows. Groups sit
  side by side as siblings: a wrapper div makes a group `first:` and takes
  away its `pt-major`.
- **Lists picked from** (models, efforts): `panel_choice`, a line-tall
  `list_row_class(on, :line)` row with a size-4 sign and a check circle when
  on. The left column's agent rows use the same `list_row_class`.
- **Colour only for the exceptional.** The pressed view button is a faint
  capsule, not the brand colour. There are no grey boxes (`box_class`) in a
  column and no headings above `text-title`.
- **Views are switched from the bar** (`view_buttons` in a browser,
  `data-shell-item="inspector"` natively). The order is Inference (the model's
  name), Machine (laptop), then Agent (ⓘ, `:info` / `info.circle`). Pressing the
  active one hides the column.

**Look at a busy agent, not an empty one.** Lists only show up when there is
something to list, so a quiet demo agent hides them. Before calling a column
change done, screenshot it on the demo (:4143) with an agent that is working
and has a sub-agent (pg-upgrade: send it a message) and one that serves a dev
server (api-docs). Open each menu too. The owner's screenshots of the live
column caught a grey box and a cramped head that the quiet agent never showed
(Dec 2026).

A rendered check of every view lives in pages_test ("every view of the right
column is built from the shared side parts"). Extend it when you add a rule.

---

### A page that has grown long is split

A page on Home's side of things (a machine, an account, a port) is about a
screen tall: what it is and how it is doing now, then a `part_row` for each
thing about it, with that thing's figure, leading to a page of its own.

- Each inner page is a route (`/machines/:id/memory`), pushed with
  `data-shell="push"` (which `part_row` does), titled with what it is and
  whose ("Memory on Mac Studio"), with `back` and `back_label` naming the
  page it is inside.
- What another page already lists is that page, kept to the one thing
  (`FleetLive`, `PortsLive`): the same board, less the column that would say
  the same on every row, with `scope` under the title saying so and leading
  to them all.
- Something wrong inside shows on its row, in tone: nobody has to open a
  page to find out.
- A line that tells the reader to do something on another page links to it.

## 1. The type scale — six sizes, and only six

| token | phone | desktop | job |
|---|---|---|---|
| `text-meta` | 14 | 13 | eyebrows, uppercase labels, timestamps |
| `text-body` | 16 | 15 | everything you READ |
| `text-lead` | 18 | 17 | headers, chat prose, list rows you tap |
| `text-title` | 20 | 20 | page section headings |
| `text-hero` | 24 | 24 | the one big number/name on a page |
| `text-display` | 30 | 34 | a page's identity: Home, named for this Loopyard (Brad, 2026-12-11: 24 read small on desktop; Apple's large title is 34) |

**Sizes live in CSS custom properties** (`assets/css/app.css` → `:root` and one
`@media (min-width: 768px)`), which the Tailwind `fontSize` tokens reference.
That is what lets the whole scale shift at ONE breakpoint while every template
keeps a single class.

Hard rules:

- **Never write a raw size.** No `text-sm`, `text-base`, `text-lg`, `text-[15px]`.
  Tailwind's default scale is REPLACED, so those generate no CSS at all — the
  element silently falls back to whatever it inherits.
- **Never write a responsive size flip** (`text-lead md:text-body`). The SCALE is
  responsive; individual elements are not. A flip means one element is two sizes
  for no reason, and it's how the same title ended up changing size on rotate.
- **A phone reads one notch up from a desk, no more.** Body is 16px, the least
  a field can be before iOS zooms the page to it; meta is 14. (It was 17/17
  until Dec 2026, which read as too big and made uppercase labels shout.)
- **A header is ONE size.** Brand, ancestors, current page, identity — all
  `text-lead`. Two sizes in one bar reads as a mistake because it is one.
- **em-relative sizes invent off-scale numbers.** `0.95em` inside 18px prose is
  17.1px, which belongs to no token. Prose headings and inline code take scale
  classes, not multipliers.
- **Inheritance must land on the scale.** `body` sets `font-size: var(--t-body)`,
  because components that deliberately take their size from context otherwise
  inherit the browser's 16px — a size the scale doesn't contain. That is exactly
  why the project·workspace identity read a notch small for days.

`test/loopyard_web/design_system_test.exs` fails the build on all of the above.
Extend it when a new rule earns enforcement; don't rely on review.

---

## 2. Components first — the DOM is a scarce resource

Treat markup as something you SPEND. Every hand-assembled copy is bytes over the
wire, nodes for a slow phone to lay out, and one more place to drift.

**Before writing a `<div>`, look for these.** They already exist and they are the
canonical rendering of the thing:

| you're rendering | use |
|---|---|
| a project + workspace | `Common.workspace_identity` |
| a top bar | `Nav.bar` / `AppHeader` / `FocusedView.layout` |
| a breadcrumb trail | `Breadcrumbs.trail` + `Breadcrumbs.current` |
| a chat/stream card | `StreamCard.band` + `StreamCard.header` |
| a sidebar section | `SideNav.section` (owns the rhythm — see ui-rhythm) |
| a status word | `Common.status_label` |
| a status dot | `Common.state_light` |
| a mobile switcher | `Nav.switcher_sheet` + `Nav.section_switcher` |
| a dashboard card | `DashboardLive.dash_card` |
| the up/down mode control | `Common.mode_nav` |

Rules:

- **A shared component does not name its own size.** `workspace_identity`
  inherits its surface, so it matches a rail, a card and a header without a
  `size` prop. It once took `size={:sm|:md}` and rendered the SAME badge at 13px
  and 16px depending on where you met it.
- **The trigger and the thing it opens must be the same object.** A switcher
  whose sheet renders different markup will shift on open. Match size, gap AND
  icon width — the title+chevron centre as one unit, so any width difference
  re-centres the title somewhere else.
- **Repetition is the signal to extract.** Three cards with identical chrome is
  how one of them drifted. Extract, then compose.
- **Delete the model with the markup.** When a pattern is removed, remove its
  helpers too — dead code describing a deleted pattern invites its return.

---

## 3. Tailwind token policy

- **Prefer stock utilities.** Reach for what Tailwind ships.
- **Add a TOKEN, never an arbitrary value.** `text-[13px]`, `min-h-[3.25rem]`
  scattered around are drift wearing a bracket. If a value is a design decision,
  name it in `tailwind.config.js` so it has one home; if it isn't, use the stock
  step.
- **Custom CSS classes are for cross-cutting behaviour, not for styling one
  element.** The whole legitimate set today: `.app-bar`, `.app-bar-secondary`,
  `.section-label`, `.tap-target`, `.markdown-body`. Each exists because MANY
  places need identical behaviour and a Tailwind class can't express it.
- **One owner per decision.** Spacing lives in `SideNav.section`. Type lives in
  the CSS vars. Pinning lives in `.app-bar`. If you're re-specifying a decision
  at a call site, that's the bug.

---

## 4. Sticky chrome + z-index layering

Layering is fixed and not negotiable per-component:

```
30  .app-bar            primary chrome (never covered)
20  .app-bar-secondary  secondary nav, pinned at top-14
10  in-content sticky   prompt bands, list headers
```

- **Equal z is not "fine" — it's DOM order deciding.** A sticky prompt band at
  `z-20` tied with the secondary bar and rode over the tabs while scrolling.
- **Sticky needs its own opaque background.** Content scrolls UNDER a bar, not
  around it.
- **Verify while actually scrolled.** A static bar in a shell whose CONTENT
  scrolls in an inner container looks pinned and isn't. That's how the header
  ended up static app-wide with nobody noticing: it only broke on the routes
  where the document itself scrolls.
- **`scroll-padding-top` on any scroller with sticky headers.** Otherwise
  `scrollIntoView` lands the target UNDER the pinned band — measured at 116px of
  a message hidden behind its own prompt.
- **Find the REAL scroll container before styling scroll.** A `min-h-screen`
  column with `overflow-y-auto` on it does not scroll — it GROWS, and the
  document scrolls instead. `scroll-snap-type`/`scroll-padding` set on that
  column apply to no scroll container at all and silently do nothing (measured:
  a 10,724px-tall "scroller" inside an 874px window). Check `window.scrollY`
  vs the element's `scrollTop` to see which one actually moved. Snap for such
  pages belongs on `html` — key it off markup with `html:has([data-…])` rather
  than reaching for JS.
- **Snap decks are PROXIMITY, never mandatory.** An item taller than the
  viewport must stay freely scrollable, because its actions are at the bottom.

---

## 5. Touch targets

- **44px minimum** for anything tappable on a phone.
- `.tap-target` expands the hit area on coarse pointers WITHOUT changing what's
  drawn — use it when the visual must stay compact (icon buttons in a bar).
- Prefer real padding for list rows: a 44px row in a list you scan wants ~60px
  and generous horizontal padding, or adjacent rows become mis-taps.
- **Actions in the same row are the SAME size.** Weight is carried by FILL —
  one filled primary, the rest ghost — never by making the alternatives
  smaller. Shrinking Skip/Chat to 40px against a 52px Answer read as three
  unrelated controls, and a stack of matching outlines made Deny look exactly
  as important as Approve. Build them from `StreamCard.action_class/1`.
- **Uniform size means DISTANCE is the only mis-tap guard**, so it has to be
  real: ~4x the within-group gap between the primary and the discard (32px vs
  8px in the question footer), with the discard placed furthest away. A
  confirm-tap is the wrong trade — it punishes every correct use to guard a
  rare wrong one.
- **Legitimate exception, stated deliberately:** inline links inside prose
  (44px breaks the paragraph).
- **A hover-only affordance doesn't exist on a phone.** `group-hover:opacity-100`
  as the only route to an action means the action is unreachable — that's how a
  clamped prompt had no way to expand.

---

## 6. Verification — measure, never eyeball

Screenshots prove layout; only measurement proves consistency. Do BOTH, at BOTH
viewports (mobile 402×874, desktop 1440×900), on every route you touched.

```
agent-browser set viewport 402 874
agent-browser open "http://localhost:4000/<route>"
agent-browser wait --load networkidle
agent-browser eval --stdin < verify.js
agent-browser screenshot out.png
```

`verify.js` should report, per route:

- **every rendered font size + count** — anything outside the scale is a bug
- **`scrollWidth - clientWidth`** — must be 0 (no horizontal overflow)
- **bar `getBoundingClientRect().top` AFTER scrolling** — must be 0
- **tappables under 44px**, excluding `.tap-target` and prose links
- **open/close a switcher and diff x/y/fontSize** — shift must be 0/0/0

Traps that have burned this exact loop:

- **`agent-browser set viewport` silently doesn't apply in a loop.** Always print
  `innerWidth` and confirm before trusting a "desktop" run.
- **Reading a size in the same synchronous block as the click** misses the style
  recalc. Read in a separate `eval`.
- **State stores messages REVERSED** for O(1) append (`summary/1` reverses for
  readers). `Enum.take(-5)` on raw state gives you the OLDEST — I once reported a
  message as lost on the strength of that.

Do not report a UI change as done without the measurements. Every "still too
small" in this codebase's history followed a confident report that skipped them.
