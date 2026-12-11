# The turn bar: what is going, and stopping it (agreed, not built)

From the owner, December 2026:

- The sidebar shows all of an agent's bars working: plain totals, one bar a
  minute, as now.
- The turn bar stacks: Claude's own steps on top of its sub-agents' in each
  minute's bar. A sub-agent's own bars are plain, not stacked.
- Tapping the turn bar raises it and shows everything working under it:
  each sub-agent and background command as a row with its own bars, how long
  it has run, and what it is doing; from there it can be opened (its task
  page) or stopped.

## How

- Counting: the server already counts `{:put, item}` a minute
  (`Agents.Server.count/4`); keep a second count for items with a `parent`
  (a sub-agent's), and per task id for the rows. Sent once a minute, as now.
- The bar is a `<details>`: the summary is today's turn bar, the body the
  rows. No JS.
- Stopping one task: Claude Code takes a `stop_task` control request with the
  task's `task_id` (2.1.340). The runner sends it like `interrupt`; the row's
  button posts it. Stopping Claude's own turn stays the round Stop button.
- Drop the lingering "Ready · N steps" bar once nothing is going, or keep it
  quiet: decide on the phone.

Shipped already: a turn over with sub-agents or commands still going reads as
working (`busy`), live bars and "Working in the background".
