# Building a Loopyard page

The web app uses Phoenix function components styled with Tailwind. Start with the
closest existing page. Keep data loading, permissions, events and copy in the
LiveView. Give the shared component the content and state it needs to render.

## Choose the composition

| What you need | What to compose |
| --- | --- |
| Page, window or sheet | UI.Frame owns shell, window, sheet, bar and place_tabs. Use UI.Display.heading for page identity. |
| Related content | UI.section and group_label for a labelled group, ruled for a divider. |
| Short navigation list | UI.Display.rows and row with an icon slot, label and optional secondary text. Let the detail wrap below the label on narrow screens. |
| Comparable records | UI.Listing.listing with listing_row. Supply cells in heading order. Use listing_note, listing_meter and listing_link inside cells. |
| An agent's details and settings | One column (`AgentLive.about`), beside the agent on a wide screen and a sheet on a phone. UI.Panel.panel_group, panel_fact and panel_stat share a grid for labels, charts and figures. There is no separate settings page. |
| Actions and forms | UI.button, icon_button, icon_link, field, input and choice. Preserve the distinction between navigation and submitting an event. Give icon-only controls an accessible label. |
| Status and usage | UI.Look supplies semantic tones and surfaces. UI.Display supplies line_icon and account_use. UI.Graph draws the bars and rings. |

For example, the People page supplies the destination and the record name.
The shared link handles focus, hover and native navigation.

```heex
<.listing lead="People" cols={["Role"]}>
  <.listing_row>
    <:title><.listing_link navigate={~p"/people/me"}>{@name}</.listing_link></:title>
    <:cell label="Role">{@role}</:cell>
  </.listing_row>
</.listing>
```

Use block for a linked cell. Set push to false for a top-level destination.
Keep an empty cell in the wide grid with blank set to true. Compact lists
omit those cells and show a label with each remaining value.

## Type and space

The CSS variables in assets/css/app.css supply values. The Tailwind config
exposes role names to templates and JavaScript. The shared brand preset lives
in packages/brand/tailwind.preset.js. App-specific surfaces live in the app config.

| Role | Below 768px | From 768px | Typical use |
| --- | ---: | ---: | --- |
| text-meta | 14 | 13 | Status, timestamps, labels |
| text-body | 16 | 15 | Rows, names, controls |
| text-lead | 18 | 17 | Prominent prose |
| text-title | 20 | 20 | Section titles |
| text-hero | 24 | 24 | Key figures |
| text-display | 30 | 34 | Page identity |

Desktop conversation text inherits the lead size through the body variable.
Use regular, medium and semibold for hierarchy. Keep weight stable on selection
so names and adjacent controls stay put. Use literal for machine text.

| Spacing suffix | Pixels | Example |
| --- | ---: | --- |
| minor | 4 | A value and its caption |
| near | 8 | Adjacent controls |
| mid | 12 | Row inset |
| major | 24 | Separate groups |
| apart | 40 | Separate regions |

Use these with gap, margin, padding and space utilities. Use geometry for
touch targets, chart dimensions, safe areas and diagram connections. Keep
those measurements in the component that owns them.

## Review findings and checks

The review covered 33 LiveView source files plus shared components, styles
and JavaScript. Five page-local SVGs moved into the icon library. Twelve link
sites across five lists use one record link. Five settings groups and seven
labelled fields now share heading and spacing rules.

The main layout failure came from using window width to decide how many
columns fit beside a sidebar. Listings now use their own content width.
They show two facts across by default, three from 32rem, and aligned rows
under shared headings from 52rem. The frame lets actions wrap below tabs.

The sidebar uses a quiet pause for a limited agent. Quota graphics and
readings warn in amber from 90% through exhaustion. Sign-in failures keep
their error tone. The fleet's early warning threshold is a separate decision.

Some native HTML remains, including hidden form values, the composer and
controls with JavaScript hooks. Preserve event bindings and keyboard behavior
when extracting a component. Review repeated controls first.

Run `mix test test/loopyard_web/design_system_test.exs test/loopyard_web/pages_test.exs`.
The source checks cover type and spacing utilities in templates and JavaScript,
page icons and copied brand hex values. They cannot tell when content clips.
In WebKit check both themes at 320 and 390px, 768–1024px with the sidebar
open, and 1280 and 1440px. Check long names, missing values, wrapped actions,
and the selected row. Wait for resize transitions to settle before measuring
scroll width. Verify keyboard and scrolling separately in the native app.
