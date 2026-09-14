# Action queue and Mind

The server owns a FIFO queue per player. New players have one waiting slot;
Mind 30 gives three, and Mind 100 gives ten. The running action is separate.
The exact capacity is `1 + floor(9 * Mind / 100)`, clamped to 1–10.

Players use the existing action menu repeatedly to enqueue work. The action
can also be repeated with **R** on the currently hovered world target, inventory
item, container item or wound. R remembers the last attempted action, even if it
failed, and uses the currently activated item. Each press submits one attempt
through the normal action queue; holding R does not repeat. Chat/text input,
open context menus and empty UI space do not trigger an action. Forage (F),
drop (G) and dig (Q) shortcuts also become the last action; the legacy wall-craft
shortcut (C) repeats its targetless craft. Place wall remains in the edge's
context menu, replacing the old R shortcut.

The action panel shows the server's waiting count and capacity. Escape stops the current
action and clears the queue. Examine and opening a container remain immediate.
Normal action validation runs when work starts, including checking that the
activated item still matches the one selected when queued. Invalidated work
fails and the next request proceeds. Waiting actions reserve no materials.

The regional owner checks capacity on every admission. Accepted durable command
identities remain pending while queued, so resending a request does not duplicate
work. The client sends the next request after admission acknowledgement, even
while accepted actions are still running, so excess requests reach the server
and are rejected immediately. Stop also discards requests not yet sent by the
client. The dispatcher waits for active work and storage holds to finish. Queue
state is transient: logout, death and region handoff discard waiting work.

Every valid crafting attempt, successful or failed, grants Mind in the same
transaction as its outcome. This covers legacy wall crafting and knapping,
Craft/Create recipes, forging, alloying, paving and construction contributions.
Previews, rejected actions and cancelled timers grant nothing. Gathering and
combat do not grant Mind. Crafting at a capped trade skill still trains Mind.

Mind begins at 1.0. Each attempt adds `0.015 * exp(-Mind / 15)`, capped at 100.
This requires approximately 6,550 attempts for level 30 and 769,000 for level
100. At 300 completed attempts a day that is about 22 days and seven years;
at 500 a day, about 13 days and four years. These are tuning assumptions, not
calendar locks: more intensive play progresses faster. Constants live in
`server/src/yonder_mind.erl`. Trade skill progression remains independent.

Wire version 22 adds Mind to the skills packet and a server queue-state packet.
Client and server must be updated together; existing saves default missing Mind
to 1.0 and persist subsequent gains normally.

Fishing and gathering worms use the same queue and R repeat path. Each Fish action
is one cast. Escape discards casts without bait consumption, catches or skill gains.
Fishing is gathering and does not grant Mind. See [fishing](fishing.md).
