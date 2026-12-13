---
name: ui-rhythm
description: Loopyard's spacing/grouping + gutter rules for ANY UI (sidebars, chat cards, option lists, panels, forms). Load this BEFORE writing Tailwind spacing/margin/gap classes on a multi-item layout — it's the fix for the recurring mistake where within-group and between-group spacing look the same, so nothing reads as a group.
---

# UI rhythm: grouping by proximity + shared gutters

> Spacing and grouping live HERE. The type scale, component-first composition,
> Tailwind token policy, sticky/z-index layering, tap targets and the
> measure-don't-eyeball verification loop live in **ui-build** — load that too
> when you're building or changing a screen rather than only adjusting spacing.

The single most-repeated visual bug in this codebase: **items that belong
together are spaced the same as items that don't**, so the eye can't see the
groups. It happened in the sidebars; it happened in the question card. This skill
is the rule that prevents it. Apply it whenever you lay out more than one item.

## The scale: five spaces, and no others

Tokens like the type sizes (`--space-*` in app.css; classes `gap-minor`,
`pt-major`, `px-mid`, `space-y-minor` and so on). A number (`pt-5`) fails
design_system_test; `0`, `px` and the `pl-9` icon indent are the only others.

| step | size | between |
|---|---|---|
| `minor` | 4px | things of one kind (an agent and the next), and within one item |
| `near` | 8px | parts that belong together: a label and its field, buttons side by side |
| `mid` | 12px | a box and what is in it: a row's, a card's, a column's own edge |
| `major` | 24px | kinds: the badge and the list, one group or section and the next |
| `apart` | 40px | regions of a page (form steps), and a page's end |

Pick by the relation, not by what looks right: is this the next of the same,
a part of the same thing, the inside of a box, another kind, or another
region? A space that is none of these is a sixth step, added here by name.
The sidebar is the exemplar (`UI.Rail`).

Moving every page onto it (2026-12-13) folded fourteen sizes into five: 2, 4
and 6px became minor; 8 and 10 near; 12 and 16 mid; 20 to 32 major; 40 to
64 apart. 48 for apart read loose between a form's steps on a phone; 40 did
not.

`first:` on a group only works if the groups are the first children of their
parent. In the sidebar they come after the badge and the tabs, so `first:pt-0`
never matched and the first group carried a whole major space under the tabs.
Use `first-of-type:` there.

## Rule 1 — Proximity makes groups. Contrast the two spacings HARD.

Two spacings exist in any grouped layout:

- **within-group** (item → item inside the same group): near-zero.
- **between-group** (group → group): generous.

**The between-group gap must be VISIBLY larger than the within-group gap —
aim for ≥4×; the scale's minor to major is 6×.** If they're within 2× of
each other (e.g. `gap-near` within, `mt-mid` between), the grouping is invisible and
you have failed this rule. That is the mistake.

In the sidebar (`UI.Rail`): rows `space-y-minor`, groups `pt-major`.

For chat cards / option lists, translate to the same ratio, e.g. options
`gap-minor`, question groups `mb-major` (6×). Never `gap-near` within + `mb-mid` between.

## Rule 2 — ONE source for the between-group gap. Never double it.

Put the group separation on ONE side only — either the previous group's
bottom margin OR the next group's top padding, not both. The sidebar's groups have no bottom space; the NEXT group's
`pt-major` is the entire gap (`pb-1 + pt-4` once read as a "visibly looser
rhythm").
`mb-*` on A **and** `pt-*`/`mt-*` on B = a double gap that reads as sloppy.

## Rule 3 — Gutters: everything shares ONE left edge.

Every text element in a panel — section label, row content, key/value pairs,
option title, option description — must align to the **same vertical gutter**.
Achieve it with **consistent horizontal padding**, not ad-hoc per-element
margins. In the sidebar the nav is `px-2`, and the heading and the rows are each
`px-3` inside it, so they land on one shared edge.

Do **not** indent a sub-item unless the indent encodes real hierarchy the reader
needs (e.g. a nested list). A radio/check dot is an anchor, not an excuse to push
the label off the gutter — keep the dot's column consistent so every option's
text starts at the same x.

## Rule 4 — One place owns the rhythm.

Spacing decisions live in ONE component (`UI.Rail.agent_list` for the sidebar).
No consumer sets its own padding; a fix in one place fixes everywhere. If you
find yourself sprinkling `mb-`/`mt-`/`gap-` on individual elements to "make it
look right," stop — centralize the rhythm so it can't drift.

## Checklist before you commit a layout

1. Is within-group spacing ≥4× tighter than between-group? (If not, fix it.)
2. Is the between-group gap coming from ONE side, not doubled?
3. Do all text elements share one left gutter (consistent px), no stray indents?
4. Is the rhythm owned in one place, or scattered across elements?

Exemplar to copy: `lib/loopyard_web/components/ui/rail.ex`.
