# Plan: modelling Doppelgang as events and listeners

Investigation only; no code was changed. Line numbers are from master at d50e63c.

## 1. How close are we today?

Closer than it looks on the recording side, further on the "apply" side.

What already works like the owner's picture:

- `State.event/2` (state.ex:147) prepends to `s.events` and bumps `event_count`. `Triggers.detect/1`
  (triggers.ex:78) reads only the events logged since `trigger_mark`, so triggers are already
  "listeners that run after events". Turn code calls `detect` then `check_state_based_actions`
  in a loop (turn.ex:259, 316, 338-348), which is the 603.2 / 704.3 rhythm.
- Generic triggers use `{event, subject, opts}` terms matched by `fires?/4` against
  `occurrences/2` (triggers.ex:607-880, about 30 clauses turning raw tuples into one occurrence
  shape). `Triggers.happened/4` (triggers.ex:305) reuses the same matcher for "this turn" conditions.
  So there is already a second, uniform event shape, just built on read instead of on write.
- `State.move/7` (state.ex:270) is a single zone-change funnel; it records `last_known`
  (603.10a look-back, state.ex:556-566) and emits `:dies` / `:leaves` plus graveyard in/out events.
- `State.draw/2` (state.ex:496) moves and logs in one function.

Where it falls short (rough inventory):

- About 190 `State.event(` calls (resolution.ex 119, casting.ex 27, damage.ex 11, rules.ex 9,
  triggers.ex 8, activation.ex 6, mana.ex 4, turn.ex 4, combat.ex 2) producing about 87 distinct
  tuple kinds with no common shape: `{:draw, p}`, `{:gain_life, p, n}`, `{:cast, p, name, id}`,
  `{:dies, owner, name, id}`, `{:attack, p, attackers}`, `{:step, step}`, `{:counters, id, kind, n, by}`,
  `{:combat_damage_to_player, p, id, player, n}`. Arity and field order vary; some carry names,
  some ids, some both.
- State change and event are two separate pipeline steps everywhere. Life is the clearest
  example: 11 direct `life:` edits (activation.ex:260, casting.ex:1589 and 1633, damage.ex:214
  and 263, mana.ex:423, resolution.ex:2665, 2669, 3386 and 3786, rules.ex:315), nine of them
  paired by hand with a `gain_life`/`lose_life`/`pay_life` event. `pay_life` is written out five times.
  Damage to a player (damage.ex:214) changes life with no life event at all (only the damage
  event), so a "whenever you lose life" listener would need a special case.
- Roughly 65 `update_player` and 69 `update_permanent/update_object` calls change state
  directly. Not all need events (tapping for mana bookkeeping, `known_top`), but counters, tap,
  untap, attach, transform, phase out and control changes each have their own ad hoc event or none.
- Events carry nothing about cause, so "if X would ..." can't be answered by a listener. A
  handful of replacement effects are pulled in at the point of use instead:
  `enters_tapped?` (state.ex:438), damage prevention/redirect (damage.ex:36-60, `prevented?`,
  `redirected`), regeneration shield (resolution.ex:2460), "exile it instead" for Adventure,
  rebound, Omen, countered (resolution.ex:1893-1920, 2572), dredge (resolution.ex:370).
  Each is hand-wired inside the code that performs the action, not found by looking for listeners.
- State-based actions are a fixed list of functions in turn.ex:338 (`destroy_creatures`,
  `zero_loyalty`, `detach`, `finish_sagas`, tokens, counters, speed, players). Their effects
  go through `State.move`, so they do emit events.
- Nothing trims `s.events`. It is cleared of meaning only by `this_turn/1` taking until
  `{:turn,_,_}` (state.ex:151).

Summary: recording is mostly there, uniformity and "apply" are not, and replacement is not a
listener kind at all.

## 2. Target design

### One event shape

A uniform tuple, cheap to build and pattern-match (a struct buys little in Elixir and costs
allocation in a hot loop):

    {kind, actor, subject, data}      # e.g. {:gain_life, p, {:player, p}, %{n: 3}}
                                      #      {:draw, p, {:player, p}, %{}}
                                      #      {:move, p, {:card, id}, %{from: :library, to: :hand, name: ..}}

`actor` is who or what caused it (a player or `{:source, id}`), `subject` is what it happens to,
and `data` is a small map. The existing `occurrence` shape in triggers.ex (kinds, object, player,
amount) is nearly this, so `occurrences/2` becomes the first thing to delete.

### One apply function

`Events.apply(s, event)` does, in order:

1. **Replacement/prevention pass** (before): collect replacement listeners that match the event
   (continuous static effects, one-shot "next time" shields, the event's own self-replacement).
   They may return a new event, a list of events, or `:cancel`. Repeat until none applies, with
   each replacement used once per event (616.1). If several apply, the affected player or object's
   controller chooses the order: one `Decision` of a new kind, skipped when there is only one.
2. **Mutate** the persistent state with a small per-kind `change/2`. This is the only place
   `life`, zones, counters, tapped etc. are written.
3. **Record** the (final) event in `s.events`, and set `s.moment` where simultaneous.
4. Return, so that `Triggers.detect` etc. can see it later. Triggers still run at 603.2 time (when a
   player would get priority), not inside `apply`; this is how the code works today and it
   matches the rules (triggers are put on the stack at the next priority).

### Listener kinds

| Kind | When | Can do | Where it lives |
|---|---|---|---|
| Replacement / prevention (614, 615) | before an event applies | change, split, cancel it | static abilities with a `replace:` term |
| Triggered (603) | after, collected at priority | queue abilities for the stack | existing `when:` terms |
| State-based (704) | when a player would get priority, repeated | emit events, all in one moment | the list in turn.ex:338, rewritten as `{condition, event}` rules |
| Continuous / layers (611, 613) | never an event | computed from state on read | `Characteristics` stays as is |

### Where the awkward parts fit

- **Stack and priority**: not events themselves, but moving between zones is. `cast` = a `:move`
  hand to stack plus a `:cast` event; resolving = `:resolve` then effects as events;
  passing priority is a state change by the agent loop and need not be an event (it is not
  something an ability can see). Decisions remain outside the event system: an agent answers,
  and the answer starts events.
- **Special actions** (play a land, 116): events with no stack object, same path as any other.
- **Simultaneous events** (combat damage, 510.2; a mill of 3; draw 2; a wrath): `apply_all(s, events)`
  gives them one `moment`. Replacements run per event first, then all mutations, then all records,
  so look-back (603.10) sees the state before any of them (`last_known` captured before the
  group's mutations). This is what `deal_all/3` (damage.ex:44) already does by hand.
- **Draw N, one at a time**: each draw is its own event with its own moment (121.2), correct as
  today (`draw_n`).
- **Event chains**: an event's apply may return follow-on events (a `:destroy` becoming a
  `:move` to the graveyard becoming `:dies`). Model this as events that carry a `cause` so
  "dies" is the result of "destroyed", needed for "if it would die" and for regeneration.
- **Game end**: the `:lose` event (704.5a/b/c) is the last one in a chain; `check_players`
  (turn.ex:574) becomes the SBA that emits it.

### Ordering rules

- 616.1 replacements: affected object's controller (or the affected player) picks; self-replacement
  effects first (616.1a), then control-changing, then back-up as enters-with-counters, then others.
  Implement as one sort key per effect plus a decision if more than one remains in a group.
- 603.3b triggers: already `Triggers.put_on_stack` (APNAP), unchanged.
- 704.3: SBAs all at once, then re-check. Already so; with events it means one `apply_all` and a
  shared `moment`.

## 3. Is "everything is an event" right per the Comprehensive Rules?

Largely yes; the rules themselves talk this way ("event" in 614/615/616/603: "an event" is anything
a replacement or trigger can see, and 614.1 "an event that would happen"). Places where it bends:

- **Continuous effects are not events** (611): "creatures you control get +1/+1" is computed. The
  proposal keeps `Characteristics` as read-time computation. Do not try to turn them into events.
- **Look back in time** (603.10): leaves-the-battlefield and phase-out triggers use the board as it was
  before. `last_known` already does this; an event model needs "snapshot before apply" for each
  moment, which the group-apply above provides.
- **Intervening "if"** (603.4): checked when the trigger fires and again on resolution, against the
  state then, not the event; `condition_holds?` (triggers.ex:109) already does the first check.
- **Simultaneity**: the rules have no strict "one at a time"; many things happen at once (combat damage,
  SBAs, a spell's multiple steps are sequential though: 608.2c "in order"). So "exactly one event"
  is false in general; "one moment at a time" is true and is what `moment` models.
- **Not all state changes are events**: casting steps (601.2) in the middle of an action, tapping lands
  for mana as a cost, choosing modes. Treat only things that a card can respond to as events, and
  keep bookkeeping (`known_top`, `activated`, `drew_from_empty` flag) as plain state.
- **Replacement is not a trigger**: it modifies the event instead of reacting. The design needs
  the pre-apply pass; a pure after-the-fact event log can't express it.
- **Costs**: paying life is a cost payment that is also a "lose life" event for triggers. Fine as long as it
  goes through apply (with replacement such as "can't lose life" applying).

## 4. Migration plan

Each step keeps the full suite green and is independently useful. Sizes are rough line counts of
changed code. Do them in this order; stop after any step.

1. **`Events` module + life (about 150 lines).** New `Doppelgang.Events.apply/2` with just
   `:gain_life`, `:lose_life` (and `:pay_life` as a lose with a cost flag). Replace the 11
   hand-written `life:` edits with calls. Keep the old tuple shapes in `s.events` at first (apply
   writes them), so triggers.ex is unchanged. Unlocks: one place for life, and damage to a player
   emits a `:lose_life` too (fixes the missing event, damage.ex:214).
2. **Replacement pass for life (about 200).** Add the `replace:` listener kind to the parser
   (oracle/trigger.ex or effect.ex) for the simplest shape: "If you would gain life, you gain that much
   plus 1 instead" / "can't gain life" / "if you would lose life ...". Run it inside `apply`. Unlocks:
   a first generic replacement read from oracle text, and the pattern for all others. Add the
   ordering decision only when two apply (rare; may be a deterministic order first).
3. **Zones (about 300).** Make `State.move` (state.ex:270) build a `{:move, ...}` event and go through
   `apply`; keep emitting `:dies`/`:leaves`/graveyard tuples derived from it. Fold `draw`, `mill`,
   `discard` into it. Unlocks: "if a card would be put into a graveyard, exile it instead" (Rest in
   Peace, Leyline), "enters tapped", "enters with counters", and a clear cause chain
   (`destroy -> move -> dies`). `enters_tapped?` and the "exile instead" special cases in
   resolution.ex:1893-2572 become listeners one at a time.
4. **Counters, tap/untap, attach, transform (about 250).** Same treatment, through one
   `change/2` each. Unlocks: "if you would put counters, put twice" (Hardened Scales), "can't be
   untapped", doubling effects.
5. **Damage (about 250).** Move `prevented?`/`redirected` (damage.ex) and Phantom Nomad's counter
   into the replacement pass; `deal_all` becomes `apply_all` of damage events. Unlocks: prevention
   shields, protection, redirect, "if damage would be dealt, ..." generically.
6. **Uniform event shape (about 600, mechanical, in slices).** Change tuples to
   `{kind, actor, subject, data}` one kind at a time, deleting each `occurrences/2` clause as its kind
   moves (30 clauses in triggers.ex:607-880) and each hand-written `triggered/2` clause (11 in
   triggers.ex:154-295) that turns out to be just a `when:` term. Unlocks: `happened/4` and
   conditions work on every event with no per-kind code; fewer parser/engine pairs for new triggers.
7. **SBAs as rules (about 200).** Rewrite turn.ex:338 list as `{check, event}` pairs run through
   `apply_all`. Unlocks: player loss as a normal event ("you can't lose the game", "if you would lose
   the game, instead ...") and a place to add new 704 checks.
8. **Stack object events (about 300).** `cast`, `resolve`, `counter`, `fizzle` as events through
   `apply`; spells' effects emitted as events. Biggest and last; only worth it if 1-7 pay off.

Throughout: add a test per migrated kind comparing the event log and state before/after on a
few card scenarios (the 1157 tests already cover behaviours; the log shape is only
covered through triggers).

## 5. Risks

- **Performance.** Bots play thousands of games, and `events` is a growing list. Today an event is a
  cons plus a small tuple; the proposed 4-tuple with a map costs more. Mitigations: keep `data` as a keyword
  or a tuple, not a map, on hot kinds; trim `events` at each turn start into a small `last_turn`
  summary plus counters (nothing reads further back than the current turn, `this_turn/1`, except
  resolution.ex:3029 `since` and the viewer, so check those); and benchmark games/second after step 1 and
  step 3 before going on. The replacement pass must be a quick no-op when no replacement
  listeners exist: index replacement effects by event kind once per state change, not scan every
  permanent per event.
- **Search / look-ahead.** `Agents.Search` copies the whole state per sample (immutable, so cheap) and
  plays on. Growth in `events` per copy is shared structure, but the replacement scan runs per event per
  sample; the no-op fast path above is what keeps that fine. Determinization (determinize.ex) rebuilds
  hidden zones; events naming hidden cards (`{:draw, p}` already hides the card, but `:move` data
  with `name` would leak it to the opponent's view and to knowledge.ex) so hidden-zone events must
  carry the id only and the viewer must filter, as `view.ex` does now.
- **Trigger timing regressions.** `moment` and `trigger_mark` logic is subtle (603.10 look-back, merge_once
  for combat damage). Group-apply must preserve `moment` sharing exactly; test combat damage triggers
  first.
- **Parser reach.** Replacement text has many wordings ("instead", "if ... would", "as ... enters",
  "enters with"). Per the unify-variants rule, add one grammar construct and one engine term per
  rule shape, and let unreadable text raise.
- **Ordering decisions** add a new decision kind agents must handle (agents/*.ex, decision.ex); start with
  a deterministic order and add the choice only when a real card needs it.
- **Scope creep.** Steps 1-3 give most of the benefit; steps 6-8 are mostly cleanup. Decide after step 3
  whether the uniform shape is worth the churn.
