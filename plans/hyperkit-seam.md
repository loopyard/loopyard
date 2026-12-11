# The seam between Loopyard and Hyperkit

Rewritten 2026-12-11 from an audit of both repositories (Loopyard on
Hyperkit 0.34.0). The rule: Hyperkit takes what any app in the shell would
want, and nothing about agents, ports, people or the relay.

## Done

- Pictures: copies made by width and asked for by `?w=` (0.33.3–0.33.4);
  Loopyard uses Hyperkit's size list and type check, no copy of its own.
- `settle()` (the page put back after WebKit moves it for the keyboard),
  `openOutside()`, `keepListening`, `saidSince`, `sharesMicrophone`: in
  Hyperkit's `shell.js` and `dictation.js` (0.34.0); Loopyard's app.js and
  dictation.js call them.
- Build gates removed: `previews?` (build 65) and the unused `wide_items?`.
- The title in the page, native panes, the Mac sheet's close, Quick Look for
  pictures, `/attach` and `/model` as declared sheets: done in 0.27–0.31.

## Still worth doing

1. **The panes connect param.** Loopyard sends `panes: !!window.shellBus`.
   `shellBus` is on every app screen, phones too; what says the app draws
   panes is `html.shell-panes`. Today this is harmless (the page's columns
   show only at 768px and up, which is exactly when `shell-panes` is set),
   but the honest signal is `shell-panes`. Hyperkit could offer
   `shellParams()` (JS) and `Hyperkit.Shell.panes?/1` (Elixir). S.
2. **Baseline shell CSS.** The rules protocol.md tells every app to write
   (safe areas, `--shell-inset-*`, hiding pane copies under `shell-panes`)
   could ship as `hyperkit/shell.css`. Loopyard's are in app.css around
   lines 162–172, 242–250, 323–328. S, but every page should be looked at
   after.
3. **A fits-its-window signal for settle().** Loopyard passes `.h-page`.
   A protocol attribute (`data-shell-fits`) would let settle() find the page
   without a selector. S, with a protocol section.
4. **The `native_sheets` setting** (agent_live.ex) is a flag in all but name:
   decide whether + and the model open native sheets in the app, then drop
   the setting and the path not taken.

## Not doing

- Removing old names from Hyperkit's protocol (`data-scope-*`, `#facet-rail`,
  build notes): a name on the wire is forever (Hyperkit AGENTS.md), and
  other apps may use them.
- Moving the Scroll, Composer, Tail, Elapsed hooks: they are this app's
  behaviour, not the shell's.
- The Dismiss hook: it clicks Loopyard's own `[data-dismiss]` link.

## Unbuilt from the earlier plan, still open

`data-shell-drawn`, `data-shell-priority`, menus and pickers declared on a
button (`data-shell-menu` is title-only today), a tap-through UI test target.
