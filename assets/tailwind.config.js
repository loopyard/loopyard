const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

module.exports = {
  // Touch screens must never wear sticky :hover state — iOS keeps a tapped
  // element's hover styles until you tap elsewhere, which made a changed
  // question answer look like TWO selections (old row still hover-tinted).
  future: { hoverOnlyWhenSupported: true },
  darkMode: 'media',
  content: [
    "./js/**/*.js",
    "../lib/loopyard_web.ex",
    "../lib/loopyard_web/**/*.*ex",
    "../packages/brand/lib/**/*.{ex,heex}"
  ],
  // Brand tokens (colors.brand.*) — the shared palette, same preset the
  // marketing site consumes. See packages/brand/tailwind.preset.js.
  presets: [require("../packages/brand/tailwind.preset")],
  theme: {
    // THE TYPE SCALE — six sizes, each with a job, each visibly a step.
    //
    //   meta  13  labels (.placard), timestamps, what is said about a thing
    //   body  15  EVERYTHING you read — prose, rows, names, buttons, inputs
    //   lead  17  a prose heading, the drop overlay
    //   title 20  a page's title, a figure
    //   hero  24  a prominent name or number
    //   display 34  the page identity
    //
    // (Desktop sizes; a phone runs a step larger, see app.css.)
    //
    // This REPLACES Tailwind's default scale rather than extending it, on
    // purpose: `text-sm` and `text-base` no longer exist, so the drift that
    // produced NINE rendered sizes — four of them (13/14/14.25/15/15.2) inside
    // a 2px band, differences too small to read as hierarchy but big enough to
    // look like a mistake — cannot come back by habit. If you reach for a size
    // that isn't here, the answer is one of these six.
    //
    // The SIZES are CSS custom properties (assets/css/app.css) so the whole
    // scale can shift at one breakpoint — bigger on a phone, smaller on a
    // desktop. Doing it there, once, is what keeps `md:text-body` out of the
    // templates; a per-element responsive flip is still banned, and tested.
    fontSize: {
      meta: ['var(--t-meta)', '1.4'],
      body: ['var(--t-body)', '1.5'],
      lead: ['var(--t-lead)', '1.55'],
      title: ['var(--t-title)', '1.4'],
      hero: ['var(--t-hero)', '1.25'],
      display: ['var(--t-display)', '1.1']
    },
    extend: {
      // The app's own surfaces. The brand palette is shared with the site and
      // stays as it is; here the canvas is plain white with a cool grey beside
      // it, and the dark side is a cockpit at night: near black, a little blue.
      colors: {
        brand: {
          paper: "#ffffff",
          "paper-shade": "#f5f6f7",
          ink: "#0b0d10",
          "ink-raised": "#12161b"
        }
      },
      // Corners are tight, as on an instrument, and set here once.
      borderRadius: {
        lg: "6px",
        xl: "8px",
        // The message box: a round 44px button 10px inside it has the same
        // centre as its corner, and it sits in a phone's own round corner.
        // Less round on a wide screen (`--box-corner`, app.css).
        "4xl": "var(--box-corner)"
      },
      // The ULTRAWIDE cutover. Below it the chat's prompt bands + composer run
      // edge-to-edge of the pane (a bar touching the sides is the normal look);
      // at/after it the document column breaks off the edges and centers —
      // only because a full-bleed bar across an ultrawide monitor looks silly.
      screens: {
        wide: '1920px',
        // Below a width. Written out because Tailwind makes no max-* of its
        // own once any screen is `raw` (`coarse`, below): it drops every
        // max-md: class without a word.
        'max-sm': { raw: '(max-width: 639.98px)' },
        'max-md': { raw: '(max-width: 767.98px)' },
        // A touch screen: a control is a finger's height there, and the
        // height of the text beside it under a pointer. Height follows the
        // pointer, never the width (a narrow pane on a Mac is still a Mac).
        coarse: { raw: '(pointer: coarse)' },
      },
      // A value used in three places is a DESIGN DECISION, not a one-off, and
      // it needs a name or it drifts: two Stop buttons ended up with 2px and
      // 3px corners because nobody could see the other one. These are the
      // repeats that earned a token.
      spacing: {
        // The radio / check dot in a question's options.
        dot: '18px',
        // The spacing scale (app.css), the only spaces there are: minor,
        // near, mid, major, apart.
        minor: 'var(--space-minor)',
        near: 'var(--space-near)',
        mid: 'var(--space-mid)',
        major: 'var(--space-major)',
        apart: 'var(--space-apart)'
      },
      // Labels and values side by side: the labels take the width of the
      // longest, the values start right after it on one edge.
      gridTemplateColumns: {
        pairs: 'max-content minmax(0, 1fr)',
        // A ranked row: its place, its name, its half hour, its figure on
        // one edge down the list.
        ranked: '1.5rem minmax(0, 1fr) auto 5rem',
        // The same without a place: a figure over its own half hour.
        series: 'minmax(0, 1fr) auto 5rem',
        // A board of tiles: as many columns as fit at a tile's least useful
        // width, on any screen, so no breakpoint decides it and no tile is
        // squeezed (a tablet beside the rail) or stretched (a 5K display).
        tiles: 'repeat(auto-fill, minmax(min(18rem, 100%), 1fr))'
      },
      fontFamily: {
        // System stacks only — no custom font downloads. The system sans
        // is the one family for everything (<body class="font-sans">); mono
        // is for machine text only, through `.literal` (app.css).
        serif: ['ui-serif', 'Georgia', 'Cambria', '"Times New Roman"', 'Times', 'serif'],
        sans: ['ui-sans-serif', 'system-ui', '-apple-system', 'BlinkMacSystemFont', '"Segoe UI"', 'Roboto', 'sans-serif'],
        mono: ['ui-monospace', 'SFMono-Regular', 'Menlo', 'Monaco', '"Cascadia Code"', 'Consolas', 'monospace'],
      },
    },
  },
  plugins: [
    plugin(({addVariant}) => addVariant("phx-click-loading", [".phx-click-loading&", ".phx-click-loading &"])),
    plugin(({addVariant}) => addVariant("phx-submit-loading", [".phx-submit-loading&", ".phx-submit-loading &"])),
    plugin(({addVariant}) => addVariant("phx-change-loading", [".phx-change-loading&", ".phx-change-loading &"])),

  ]
}
