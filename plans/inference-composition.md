# Composable inference sessions

Keep one Loopyard agent, its conversation, files, drafts and links intact as the person changes accounts, models or providers. A person reading a Claude task should still be able to inspect it after switching to OpenAI. A pending approval from Claude must never authorize a Codex action.

This follows #90 and #3. It covers how the running agent and its screens adapt as integrations come and go. Related work includes native features (#8), live model choices (#91), browser tests (#92), skills (#94) and sub-agent attribution (#96).

## Architecture

Loopyard owns the durable record. A provider supplies a launch adapter and optional integrations. Compose the effective set from adapter support, negotiated session features and the active model. Share implementations where semantics match. Allow provider-specific actions and views. An absent integration contributes no live controls. Keep historical renderers available independently.

Use the existing agent ID and process incarnation as the generation. Scope requests, child sessions, subscriptions, timers and replies to their owner. Check ownership on the server even when a stale browser still shows the old button. Reconcile feature changes within a generation when a model changes.

## Delivery checklist

- [x] Extract provider launch and session policy. Separate handoff prompts from Claude. Clear incompatible model, effort and context on moves, including replay.
- [ ] Bind interactive controls to their generation. During drain, keep necessary responses available and block new incompatible work. Expire controls on confirmed exit. Reject late replies and events even when request IDs repeat.
- [ ] Reconcile the chat, open sheets and task windows from the same capability snapshot. Preserve scroll, drafts, attachments and historical links. Stop obsolete polling and subscriptions.
- [ ] Separate plan checklists from running work. Map Claude tasks and Codex child sessions into shared task history. Route child messages, usage and approvals by session. Test nested and parallel children, completion, failure, cancellation and replay before enabling ACP subagents.
- [ ] Add background command tracking, questions, steering, rewind and usage per supported adapter. Expose provider-specific features without requiring a counterpart.
- [ ] Test both switch directions, same-provider account moves, model changes, startup failure, limit recovery, crash during drain and reconnect to a surviving process. Ensure interrupted work is marked accurately and no message or approval is replayed twice.
- [ ] Verify on an isolated server at phone and desktop widths with two clients. Keep an approval and task page open across a switch. Test old logs and a provider missing optional integrations.

## Completion criteria

A new provider can use the common lifecycle with only its supported integrations. A failed start leaves the conversation readable and retryable. Reconnecting to the same process restores its controls. A replacement never inherits the old process's authority. History, costs and attribution remain tied to the original work.
