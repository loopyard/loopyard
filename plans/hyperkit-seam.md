# The seam between Loopyard and Hyperkit

A reconciliation of what Hyperkit (the native app frame, 0.17.1 + PR #37) draws
and what Loopyard's pages declare, done after a day of dead ends in the app
(a fit sheet drawing its page outside it, a Model page taking a Mac window with
no way back, a dead ✕, Home with no way back to an agent, a title over the
sidebar, a toolbar spilling into ››). Source: two read-only inventories with
file:line citations for every claim (Hyperkit at `origin/main` 4f4f4d9 and PR
#37; Loopyard at 2c78411..a10e5c1). Nothing here is built yet.

## Why it keeps breaking

1. **Hiding is guesswork.** Hyperkit never hides anything in a page. It sets
   classes on `<html>` (`shell-native` under 768 px, `shell-toolbar` in any
   window with a toolbar), and the page's CSS hides its own controls on the
   assumption that the app drew a replacement. Nothing checks that it did. So a
   page hides its header under `shell-native` while the app draws no bar
   (a root with no header), hides a gear that has no toolbar copy, hides a "new
   agent" plus on pages that declare no `add` item. Most dead ends below are
   this one fault.
2. **Controls with no declaration get hacked.** Hyperkit has no menu or popover
   anchored to an element (only to the title), no native photo/camera/file
   picker, no alerts, no way to rank toolbar items. Loopyard filled the gaps
   with web menus (not native), then sheet pages (the wrong tool for a menu),
   and both broke.
3. **Versions drift.** The app runs Hyperkit 0.17.1; the server's Elixir
   package is pinned at 0.14.0; Loopyard's doc says 0.6.0; comments cite
   0.15–0.17. The server branches on the app's build number (24) for behaviour
   Hyperkit versions by its own number.
4. **Nothing taps through it.** Checks were page tests, desktop Chrome and
   simulator screenshots. Presentation and dismissal bugs live exactly where
   those do not look.

## The contract (proposed)

Rules both sides keep. A change that breaks one is a bug, whatever else it fixes.

1. **Every screen has a way out the app draws.** A pushed screen: back. A sheet
   or popover: close (✕ on a phone, Done on a Mac, Escape and ⌘. on a
   keyboard). A root: the sidebar or drawer. If the page's declaration fails
   (a presentation not honoured, a page loaded in place on a wide root), the
   app still draws one: it keeps its own history on every root.
2. **The app tells the page what it drew; the page hides only that.**
   Hyperkit sets `data-shell-drawn="title back close add sidebar inspector …"`
   on `<html>` after each render, listing the roles it actually put on screen.
   Pages hide a web control with `[data-shell-drawn~="add"] .web-add { … }`, never
   with `shell-native` / `shell-toolbar` alone. Those classes stay for layout
   (widths, insets), not for hiding controls.
3. **One control, one owner.** Each capability below names who draws it at
   each size: the app (native) or the page (web). Never both, never neither.
4. **The toolbar has a budget.** Hyperkit ranks items (`data-shell-priority`)
   and drops the lowest instead of letting AppKit bury them in ››. A page
   declares at most the items its most important screen needs.
5. **Menus and pickers are declared, not built.** A page marks a button as a
   menu, and its items are ordinary links/buttons; the app shows a real
   NSMenu/UIMenu anchored to that button and clicks the item chosen. A file
   input marked for photos/camera/files gets the system's own pickers. A
   browser shows the page's own menu.
6. **New native behaviour ships behind a server switch** until it has been
   tapped through on a real iPhone and Mac (as `native_sheets` is now).
7. **One version.** The app and the server's Hyperkit Elixir package move
   together; the server asks for features by the app's Hyperkit version, not
   by Loopyard's build number.

## Matched table

Owner after the fix: **App** draws it natively, **Page** draws it in HTML.

| Capability | Hyperkit today | Loopyard today | Problem | Contract |
|---|---|---|---|---|
| Title | Phone: header title wins, centred. Wide/Mac: document title first, leading; with `pageUnderBar` starts at sidebar edge + 20 | `data-shell-title` on header; `<title>` is "Agent · state" | Wide shows `<title>` ("Bugs · In the background"); on Mac the title sits over the gray sidebar | App, one rule at every width (header title, then `shell:title`, then `<title>`). Investigate the sidebar-edge report (bridge `sidebar` message vs `aside[data-shell-sidebar]` width at load) |
| Back | Phone: system ‹; root's declared back only on narrow. Wide roots never get back; WebKit back off | `data-shell-item="back"` links, hidden by CSS in the app | Wide root after an in-place load has no back (dead end #6); `/chat` in a Mac window has none (#1) | App: back on every non-first screen of a root, at every width (rule 1) |
| Sheet close | Phone ✕ (moves leading beside an item); Mac round ✕ that took clicks only on its strokes (PR #37: Done in a sheet bar) | Pages put their own Done/Cancel/close links, sometimes also `data-shell-item="back"` with `dismiss` | Declared close can be filtered out while the ✕ is suppressed (dead ends); `/accounts/new` has none | App: ✕/Done always; a page's own close only adds to it, never replaces it |
| Sidebar | Wide: toolbar fold (also drawn inside sheets); phone: drawer | Rail on `focus` pages and (since today) on Home/places; rail drawn inside sheet pages too | Rail and fold inside sheets; fold only read when a header exists | App draws the fold only on roots; page never renders the rail in a sheet |
| Home | Toolbar `home` item if declared | `home` item only on `/agents/:id` and only for app build > 24; rail mark links home on every page | Duplicate mark under the traffic lights; no Home on most Mac pages; no obvious way Home | Page: **Home is the first row of the sidebar** (Mac/iPad) and of the drawer (phone), selected like any agent row, as Mail's and Finder's sidebars put their top place first. No floating mark, no toolbar house. |
| New agent (+) | `add` item | Declared on Home/Accounts; hidden rail plus everywhere else; none on `/agents` (drawer) | No way to make an agent from most pages in the app | App on every root (`add` item), page plus shown only when not drawn |
| Settings / gear | `action` item | Gear in hidden phone header; agent gear is an `action` item without toolbar copy | Settings reachable on phone only via the drawer; `/chat` gear unreachable in a Mac window | App: gear as an `action` item at every width |
| Composer + (attach) | Nothing for menus or pickers; WebKit file menu; Mac Open panel | Web menu/sheet; native sheet pages behind `native_sheets` (off) | Web menu not native; sheet pages broke | App: declared menu (rule 5) with native pickers; page menu in a browser |
| Model / effort | Title menu only (`data-shell-menu` on the title) | Web dropdown; `/model` sheet behind the switch | Same | App: declared menu anchored to the button |
| Toolbar items | No priority; AppKit overflow (››) | Mark, title, sidebar, home, add, inspector on agent pages | Items buried in ›› | App ranks and drops (rule 4) |
| Tabs / sections | Phone: glass tab bar; wide: segmented control | One hidden `drawer_tab`, emitted on some sheet pages and on watch pages | Drawer tab on sheets and on watch pages (owner-only targets) | Page emits it only on owner roots |
| Pictures | Sheet; phone ✕ + Share item | `patch` + `data-shell="sheet"` + `data-shell-share`; detail head hidden in app | Mac sheet title wrong (fixed in PR #37), Share placement | App (PR #37 bar), page head only when not drawn |
| Sound / Aural | — | Two controls: an Aural waveform link opening `/aural` in a new window (`target=_blank`), and a speaker toggle for the sound bed, both in the rail foot; on a phone only in the hidden header | Reads as two unexplained icons; a new window from a sidebar; gone on phones | **Open question for the owner** (see below) |
| Usage ring | — | Rail foot | Fine | Page |
| Probe, file panel, share, downloads, held links | Drawn (see inventory) | Declared where needed | — | Unchanged |

## Dead ends to fix (from both inventories)

Fix in Hyperkit (they hurt every app):
1. Wide root after an in-place load has no back; keep root history and draw back (rule 1).
2. A sheet's own declared close can be filtered out while the ✕ is suppressed; always draw ✕/Done (Mac: PR #37 bar).
3. Presentations silently not honoured (cold start, one already up, hidden lane, modified click) load inline with no ✕; queue or present anyway, or draw back.
4. A page declaring `sheet` only by meta on a live redirect never becomes one.
5. Title popover and Mac popovers have no close control besides clicking outside; give them Escape at least.
6. A sheet landing that never reports stays up blank.
7. Outdated build with no `updateURL` is a full stop.
8. Docs vs code: about 16 contradictions (hiding, inspector "anywhere", auto-push "on a phone", ⌘[, `shell-action` verbs that do nothing, interfaces.md generally out of date). Fix the docs or the code, one by one.

Fix in Loopyard:
1. `/agents/:id/chat` in a Mac window has no way out (header hidden, no rail).
2. Task sheet on wide: only the rail leads out.
3. `/agents/new` with no accounts: only "Add an account".
4. New agent unreachable from the drawer (`/agents`) and from most Mac pages.
5. Rail, sidebar fold and inspector inside sheet pages; `drawer_tab` on `shell` sheet pages and on watch pages.
6. `/attach` and `/model` don't declare `data-shell-present="sheet"`.
7. Sound and Aural unreachable on a phone in the app.
8. Inconsistent `data-shell` on links to the same place (`/agents/:id` is `inline`, `push` or nothing depending on the link).
9. Stale comments ("Home has no column of agents"), the 0.6.0 doc, `wide_items?` gating on build 24, Elixir package pinned at 0.14.0.

## Open questions

1. **Aural.** Today: a waveform icon that opens the Aural page in a new
   window, and a speaker icon that turns the sound bed on and off, side by
   side at the foot of the sidebar. Options: (a) one speaker toggle only, with
   Aural's page under Settings; (b) a Sound row in Settings, nothing in the
   sidebar; (c) remove Aural from the app entirely.

## Guardrails

- **A tap-through UI test target** in `loopyard/apps` (XCUITest, iPhone and
  Mac, against a demo server): open every root, every sheet, every menu, and
  assert there is a drawn way out on every screen reached; fail the build if
  not. Run before every TestFlight build (`bin/testflight` refuses otherwise).
- **Hyperkit contract tests** for rule 2 (`data-shell-drawn` lists exactly
  what was drawn) and rule 1 (every presented or pushed screen has a close or
  back), at each size class.
- **Server switches** for new native behaviour (rule 6), off until walked on
  a device.

## Order of work

1. Hyperkit: `data-shell-drawn` (rule 2), back on every non-first screen
   (rule 1), always-drawn close (merge PR #37 into this), toolbar priority
   (rule 4). Contract tests. One release.
2. Loopyard: move every hide rule onto `data-shell-drawn`; fix its nine dead
   ends; align the Elixir package and docs to the same Hyperkit version.
3. Apps: the tap-through UI test target; gate `bin/testflight` on it.
4. Hyperkit: declared menus and pickers (rule 5), with the same tests; then
   Loopyard's + and model use them; the web menus remain for browsers.
5. Only then: fit sheets and other polish.
