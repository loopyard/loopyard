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

## The scale: minor and major

Two named spaces, tokens like the type sizes (`--space-minor`,
`--space-major` in app.css; classes `gap-minor`, `mt-major`, `space-y-minor`,
`pt-major` and so on):

| step | size | between |
|---|---|---|
| `minor` | 4px | things of one kind: an agent and the next, tabs and the list they sort |
| `major` | 24px | kinds: the badge and the list under it, one group and the next |

Reach for a step before a number. A new space that is neither is a third step
to add here, by name, not a `pt-5` in one template. The sidebar is the
exemplar (`UI.Rail`): badge, major, the tabs, minor, the agents a minor apart,
each group a major after the last.

Inventory when the scale was set (2026-12-13), for what is still to move onto
it: vertical spacing used fourteen sizes (0.5, 1, 1.5, 2, 2.5, 3, 4, 5, 6, 7,
8, 10, 12, 16), most often 2, 3, 1, 4 and 6; rows came in 28, 32, 36, 40, 44
and 56px heights (rail 32 on a desk and 44 on a phone, page rows 44, the
details panel 28).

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
each other (e.g. `gap-2` within, `mb-5` between), the grouping is invisible and
you have failed this rule. That is the mistake.

In the sidebar (`UI.Rail`): rows `space-y-minor`, groups `pt-major`.

For chat cards / option lists, translate to the same ratio, e.g. options
`gap-1`, question groups `mb-8` (~8×). Never `gap-2` within + `mb-5` between.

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
