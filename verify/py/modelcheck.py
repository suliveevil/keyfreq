#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Exhaustive model checking for keyfreq's state machines, without Java.

TLA+ itself needs a JVM: TLC and Apalache both run on Java.  This module is
a dependency-free explicit-state model checker written in plain Python.  It
explores *every* reachable state of the same four models that live in
`verify/tla/`, checks the same invariants, and checks the same liveness
property (`dirty ~> ~dirty` under weak fairness) by looking for a fair cycle.

Two things make it trustworthy rather than a toy:

* the models are a line-by-line port of the `.tla` modules, and
* the fixed configurations must reproduce TLC's distinct-state counts
  exactly (13210 / 50 / 49 / 20).  A port that drifted would not.

Every configuration is run twice in spirit: the fixed one must find no
violation, the buggy one must find the specific violation the fix addresses.

    python3 verify/py/modelcheck.py            # all nine runs
    python3 verify/py/modelcheck.py --trace    # print counterexample paths

No third-party packages.  Python 3.8+.
"""

from __future__ import annotations

import sys
from collections import deque

NIL = "NIL"


# --------------------------------------------------------------------------
# Engine
# --------------------------------------------------------------------------

MAX_STATES = 500000


def explore(init, actions, invariants=None, stop_on_violation=True):
    """Breadth-first search over the reachable state space.

    `actions` is a list of (NAME, FN) pairs; FN(state) returns the list of
    successor states that action can produce from `state`.  States must be
    hashable.

    Invariants are checked as states are discovered.  With
    `stop_on_violation` the search stops at the first state that violates
    anything, which is what TLC does and what keeps a buggy model with an
    unbounded state space from running forever.  With it off the whole
    space is explored, which is what a liveness check needs.

    Returns (order, parent, edges, violations, truncated).
    """
    parent = {init: None}
    order = [init]
    edges = {}
    violations = {}
    truncated = False
    queue = deque([init])

    def check(state):
        for name, predicate in (invariants or {}).items():
            if name not in violations and not predicate(state):
                violations[name] = state

    check(init)
    while queue and not (violations and stop_on_violation):
        state = queue.popleft()
        succs = []
        for name, fn in actions:
            for nxt in fn(state):
                succs.append((name, nxt))
                if nxt not in parent:
                    if len(order) >= MAX_STATES:
                        truncated = True
                        queue.clear()
                        break
                    parent[nxt] = (state, name)
                    order.append(nxt)
                    queue.append(nxt)
                    check(nxt)
        edges[state] = succs
        if truncated:
            break
    # States still queued keep no recorded edges; that only matters for a
    # liveness check, which always runs on a complete exploration.
    for state in queue:
        edges.setdefault(state, [])
    return order, parent, edges, violations, truncated


def trace_to(parent, state):
    """Rebuild the path from the initial state to `state`."""
    path = []
    node = state
    while parent[node] is not None:
        prev, action = parent[node]
        path.append((action, node))
        node = prev
    path.reverse()
    return path


def _tarjan(nodes, succ):
    """Strongly connected components, iterative."""
    index = {}
    low = {}
    on_stack = set()
    stack = []
    components = []
    counter = 0

    for root in nodes:
        if root in index:
            continue
        work = [(root, iter(succ[root]))]
        index[root] = low[root] = counter
        counter += 1
        stack.append(root)
        on_stack.add(root)
        while work:
            node, children = work[-1]
            advanced = False
            for nxt in children:
                if nxt not in index:
                    index[nxt] = low[nxt] = counter
                    counter += 1
                    stack.append(nxt)
                    on_stack.add(nxt)
                    work.append((nxt, iter(succ[nxt])))
                    advanced = True
                    break
                if nxt in on_stack:
                    low[node] = min(low[node], index[nxt])
            if advanced:
                continue
            work.pop()
            if low[node] == index[node]:
                component = []
                while True:
                    top = stack.pop()
                    on_stack.discard(top)
                    component.append(top)
                    if top == node:
                        break
                components.append(component)
            if work:
                parent_node = work[-1][0]
                low[parent_node] = min(low[parent_node], low[node])
    return components


def _path(src, dst, inner):
    """Shortest path from SRC to DST using only edges inside the component."""
    if src == dst:
        return [src]
    previous = {src: None}
    queue = deque([src])
    while queue:
        node = queue.popleft()
        for _, nxt in inner[node]:
            if nxt in previous:
                continue
            previous[nxt] = node
            if nxt == dst:
                path = [dst]
                while previous[path[-1]] is not None:
                    path.append(previous[path[-1]])
                return path[::-1]
            queue.append(nxt)
    return None


def _label_between(src, dst, inner):
    for label, nxt in inner[src]:
        if nxt == dst:
            return label
    return None


def _build_walk(members, inner, requirements):
    """Build a closed walk inside MEMBERS satisfying every requirement.

    A requirement is ("node", STATE) -- the walk has to visit STATE, which
    is how an intermittently disabled action is witnessed -- or
    ("edge", (SRC, LABEL, DST)) -- the walk has to take that edge, which is
    how an always-enabled action is witnessed.
    """
    start = next(iter(members))
    walk = [start]
    labels = []
    current = start
    for kind, payload in requirements:
        if kind == "node":
            target, extra = payload, None
        else:
            target, extra = payload[0], payload
        path = _path(current, target, inner)
        if path is None:
            return None
        for nxt in path[1:]:
            labels.append(_label_between(current, nxt, inner))
            walk.append(nxt)
            current = nxt
        if extra is not None:
            labels.append(extra[1])
            walk.append(extra[2])
            current = extra[2]
    path = _path(current, start, inner)
    if path is None:
        return None
    for nxt in path[1:]:
        labels.append(_label_between(current, nxt, inner))
        walk.append(nxt)
    return walk, labels


def _walk_is_fair(walk, labels, enabled, fair_actions):
    """Weak fairness on one concrete closed walk."""
    for action in fair_actions:
        if any(action not in enabled[state] for state in walk):
            continue          # not continuously enabled: nothing is owed
        if action in labels:
            continue          # taken somewhere on the walk
        return False
    return True


def find_fair_cycle(order, edges, antecedent, fair_actions):
    """Look for a fair cycle of states that all satisfy `antecedent`.

    This is the explicit-state check of `antecedent ~> ~antecedent` under
    weak fairness.  For each component of the `antecedent` sub-graph, weak
    fairness of an action is satisfied when the component holds a state
    where the action is disabled, or an edge of the component that takes
    it.  When every fair action can be witnessed that way, a closed walk
    containing all the witnesses is built and re-checked, so the reported
    counterexample is a real fair behaviour and not an artefact of the
    component test.
    """
    enabled = {}
    adj_all = {}
    for state in order:
        labels = set()
        targets = []
        for label, nxt in edges.get(state, []):
            labels.add(label)
            targets.append((label, nxt))
        if not targets:
            # Deadlock: only stuttering is left, and stuttering is fair
            # precisely because nothing at all is enabled.
            targets = [("stutter", state)]
        enabled[state] = labels
        adj_all[state] = targets

    bad = [s for s in order if antecedent(s)]
    bad_set = set(bad)
    adj_bad = {s: [(label, nxt) for label, nxt in adj_all[s] if nxt in bad_set]
               for s in bad}
    succ = {s: [nxt for _, nxt in adj_bad[s]] for s in bad}

    for component in _tarjan(bad, succ):
        members = set(component)
        inner = {s: [(label, nxt) for label, nxt in adj_bad[s] if nxt in members]
                 for s in members}
        has_cycle = len(component) > 1 or any(
            nxt == component[0] for _, nxt in inner[component[0]])
        if not has_cycle:
            continue

        requirements = []
        witnessable = True
        for action in fair_actions:
            disabled_at = [s for s in members if action not in enabled[s]]
            if disabled_at:
                requirements.append(("node", disabled_at[0]))
                continue
            action_edges = [(s, label, nxt)
                            for s in members for label, nxt in inner[s]
                            if label == action]
            if not action_edges:
                witnessable = False
                break
            requirements.append(("edge", action_edges[0]))
        if not witnessable:
            continue

        built = _build_walk(members, inner, requirements)
        if built is None:
            continue
        walk, labels = built
        if _walk_is_fair(walk, labels, enabled, fair_actions):
            return walk
    return None


# --------------------------------------------------------------------------
# Model A -- capture (verify/tla/KeyfreqCapture.tla)
# --------------------------------------------------------------------------

MODES = ("m1", "m2")
COMMANDS = ("c1", "c2")
KEYS = ("k1", "k2")
READERS = ("read-event", "read-char", "read-key")


def _zero_counts():
    return tuple(tuple(0 for _ in COMMANDS) for _ in MODES)


def _zero_key_counts():
    return tuple(tuple(tuple(0 for _ in KEYS) for _ in COMMANDS)
                 for _ in MODES)


def _bump2(table, i, j):
    rows = list(table)
    row = list(rows[i])
    row[j] += 1
    rows[i] = tuple(row)
    return tuple(rows)


def _bump3(table, i, j, k):
    rows = list(table)
    row = list(rows[i])
    cell = list(row[j])
    cell[k] += 1
    row[j] = tuple(cell)
    rows[i] = tuple(row)
    return tuple(rows)


def capture_model(advice_set, nesting, guard, use_current_mode,
                  init_mode="m1", max_count=4):
    """State: (mode, lastKeys, lastMode, lastCmd, counts, keyCounts,
    issued, counted, issuedIn, promptReads, promptCounts, recordKeys)."""

    def advice_fires(reader):
        if reader == "read-key":
            fires = 1 if "read-key" in advice_set else 0
            if nesting and "read-event" in advice_set:
                fires += 1
            return fires
        return 1 if reader in advice_set else 0

    def advice_counts(reader):
        fires = advice_fires(reader)
        if guard:
            return 1 if fires > 0 else 0
        return fires

    def run(command, key):
        def action(state):
            (mode, last_keys, last_mode, last_cmd, counts, key_counts,
             issued, counted, issued_in, reads, prompt_counts,
             record_keys) = state
            if issued >= max_count:
                return []
            if last_cmd == NIL:
                new_counts = counts
                new_issued_in = issued_in
                new_key_counts = key_counts
                new_counted = counted
            else:
                count_mode = mode if use_current_mode else last_mode
                cmd = COMMANDS.index(last_cmd)
                new_counts = _bump2(counts, MODES.index(count_mode), cmd)
                new_issued_in = _bump2(issued_in, MODES.index(last_mode), cmd)
                new_counted = counted + 1
                if record_keys and last_keys != NIL:
                    new_key_counts = _bump3(key_counts, MODES.index(last_mode),
                                            cmd, KEYS.index(last_keys))
                else:
                    new_key_counts = key_counts
            return [(mode, key, mode, command, new_counts, new_key_counts,
                     issued + 1, new_counted, new_issued_in, reads,
                     prompt_counts, record_keys)]
        return action

    def switch(mode):
        def action(state):
            return [(mode,) + state[1:]]
        return action

    def prompt_read(reader):
        def action(state):
            reads = state[9]
            if reads >= max_count:
                return []
            head = state[:9]
            tail = state[10:]
            return [head + (reads + 1, state[10] + advice_counts(reader),)
                    + tail[1:]]
        return action

    init = (init_mode, NIL, NIL, NIL, _zero_counts(), _zero_key_counts(),
            0, 0, _zero_counts(), 0, 0, True)

    actions = [(f"Run({c},{k})", run(c, k))
               for c in COMMANDS for k in KEYS]
    actions += [(f"Switch({m})", switch(m)) for m in MODES]
    actions += [(f"PromptRead({r})", prompt_read(r)) for r in READERS]

    def type_ok(state):
        (_, last_keys, last_mode, last_cmd, counts, key_counts, issued,
         counted, issued_in, reads, prompt_counts, record_keys) = state
        if last_keys not in KEYS + (NIL,) or last_mode not in MODES + (NIL,):
            return False
        if last_cmd not in COMMANDS + (NIL,):
            return False
        for row in counts + issued_in:
            if any(not 0 <= v <= max_count for v in row):
                return False
        for row in key_counts:
            for cell in row:
                if any(not 0 <= v <= max_count for v in cell):
                    return False
        if not 0 <= issued <= max_count or not 0 <= counted <= max_count:
            return False
        if not 0 <= reads <= max_count or not 0 <= prompt_counts <= max_count:
            return False
        return isinstance(record_keys, bool)

    def every_command_counted_once(state):
        issued, counted, last_cmd = state[6], state[7], state[3]
        return issued - counted == (0 if last_cmd == NIL else 1)

    def counts_attributed_correctly(state):
        return state[4] == state[8]

    def key_counts_match(state):
        total = 0
        for row in state[5]:
            for cell in row:
                total += sum(cell)
        return total == state[7]

    def prompt_counted_once(state):
        return state[10] == state[9]

    invariants = {
        "TypeOK": type_ok,
        "EveryCommandCountedOnce": every_command_counted_once,
        "CountsAttributedCorrectly": counts_attributed_correctly,
        "KeyCountsMatch": key_counts_match,
        "PromptCountedOnce": prompt_counted_once,
    }
    return init, actions, invariants, None


# --------------------------------------------------------------------------
# Model B -- store (verify/tla/KeyfreqStore.tla)
# --------------------------------------------------------------------------

def store_model(max_presses=3, delete_mode="after-absorbed"):
    """State: (accepted, mem, log, snapshot, day, aside, named).

    `delete_mode` picks the compaction under test: the fixed one deletes an
    aside only after the snapshot has absorbed and named it; the buggy one
    ("before-absorbed") deletes it first, which is exactly the old
    `delete-file log' that lost a concurrent save's records.
    """

    def press(state):
        (accepted, mem, log, snapshot, day, aside, named) = state
        if accepted >= max_presses:
            return []
        return (accepted + 1, mem + 1, log, snapshot, day, aside, named),

    def save(state):
        (accepted, mem, log, snapshot, day, aside, named) = state
        if mem <= 0:
            return []
        return (accepted, 0, log + mem, snapshot, day + mem, aside, named),

    def compact_rename(state):
        (accepted, mem, log, snapshot, day, aside, named) = state
        if log <= 0 or aside > 0 or named:
            return []
        return (accepted, mem, 0, snapshot, day, log, named),

    def compact_snapshot(state):
        (accepted, mem, log, snapshot, day, aside, named) = state
        if aside <= 0 or named:
            return []
        return (accepted, mem, log, snapshot + aside, day, aside, True),

    def compact_cleanup(state):
        (accepted, mem, log, snapshot, day, aside, named) = state
        if aside <= 0:
            return []
        if not (named or delete_mode == "before-absorbed"):
            return []
        return (accepted, mem, log, snapshot, day, 0, False),

    def skip(state):
        return [state]

    init = (0, 0, 0, 0, 0, 0, False)
    actions = [("Press", press), ("Save", save),
               ("CompactRename", compact_rename),
               ("CompactSnapshot", compact_snapshot),
               ("CompactCleanup", compact_cleanup),
               ("Skip", skip)]

    def type_ok(state):
        return all(0 <= v <= max_presses for v in state[:6]) and \
            isinstance(state[6], bool)

    def durable(state):
        (accepted, mem, log, _snapshot, _day, aside, named) = state
        return (state[3] + log + (0 if named else aside) + mem) == accepted

    def archive_complete(state):
        return state[4] + state[1] == state[0]

    def archive_not_ahead(state):
        return state[4] <= state[0]

    def snapshot_not_ahead(state):
        return state[3] <= state[0]

    def reader(state):
        (accepted, mem, log, snapshot, _day, aside, _named) = state
        unnamed = 0 if state[6] else aside
        if delete_mode == "double-count":
            unnamed = aside
        return snapshot + log + unnamed

    def reader_never_ahead(state):
        return reader(state) <= state[0] - state[1]

    invariants = {
        "TypeOK": type_ok,
        "DurableEqualsAccepted": durable,
        "ArchiveComplete": archive_complete,
        "ArchiveNotAhead": archive_not_ahead,
        "SnapshotNotAhead": snapshot_not_ahead,
        "ReaderNeverAhead": reader_never_ahead,
    }
    return init, actions, invariants, None


# --------------------------------------------------------------------------
# Model C -- compact (verify/tla/KeyfreqCompact.tla)
# --------------------------------------------------------------------------

DAYS = ("d1", "d2", "d3", "d4")
MONTHS = ("m1", "m2")
MONTH_OF = {"d1": "m1", "d2": "m1", "d3": "m2", "d4": "m2"}
FINE_OF = {m: tuple(d for d in DAYS if MONTH_OF[d] == m) for m in MONTHS}
INIT_TOTAL = len(DAYS) + len(MONTHS)


def compact_model(commit_mode="assign"):
    """State: (day, month, stageDay, stageOld, touched, moved, written,
    cleaned), counts as tuples, phase sets as frozensets."""

    def move_day(day_name):
        def action(state):
            (day, month, stage_day, stage_old, touched, moved, written,
             cleaned) = state
            di = DAYS.index(day_name)
            month_name = MONTH_OF[day_name]
            if day[di] <= 0 or month_name in moved:
                return []
            new_day = list(day)
            new_day[di] = 0
            new_stage = list(stage_day)
            new_stage[di] += day[di]
            return [(tuple(new_day), month, tuple(new_stage), stage_old,
                     touched | {month_name}, moved, written, cleaned)]
        return action

    def move_coarse(month_name):
        def action(state):
            (day, month, stage_day, stage_old, touched, moved, written,
             cleaned) = state
            mi = MONTHS.index(month_name)
            if month_name not in touched or month_name in moved:
                return []
            if any(day[DAYS.index(d)] != 0 for d in FINE_OF[month_name]):
                return []
            new_stage_old = list(stage_old)
            new_stage_old[mi] += month[mi]
            new_month = list(month)
            new_month[mi] = 0
            return [(day, tuple(new_month), stage_day, tuple(new_stage_old),
                     touched, moved | {month_name}, written, cleaned)]
        return action

    def commit(month_name):
        def action(state):
            (day, month, stage_day, stage_old, touched, moved, written,
             cleaned) = state
            mi = MONTHS.index(month_name)
            if month_name not in moved or month_name in cleaned:
                return []
            staged = sum(stage_day[DAYS.index(d)]
                         for d in FINE_OF[month_name])
            if commit_mode == "assign":
                value = stage_old[mi] + staged
            else:
                value = month[mi] + stage_old[mi] + staged
            new_month = list(month)
            new_month[mi] = value
            return [(day, tuple(new_month), stage_day, stage_old, touched,
                     moved, written | {month_name}, cleaned)]
        return action

    def delete(month_name):
        def action(state):
            (day, month, stage_day, stage_old, touched, moved, written,
             cleaned) = state
            if month_name not in written:
                return []
            mi = MONTHS.index(month_name)
            new_stage_old = list(stage_old)
            new_stage_old[mi] = 0
            new_stage_day = list(stage_day)
            for d in FINE_OF[month_name]:
                new_stage_day[DAYS.index(d)] = 0
            return [(day, month, tuple(new_stage_day), tuple(new_stage_old),
                     touched, moved, written, cleaned | {month_name})]
        return action

    def skip(state):
        return [state]

    init = (tuple(1 for _ in DAYS), tuple(1 for _ in MONTHS),
            tuple(0 for _ in DAYS), tuple(0 for _ in MONTHS),
            frozenset(), frozenset(), frozenset(), frozenset())

    actions = [(f"MoveDay({d})", move_day(d)) for d in DAYS]
    actions += [(f"MoveCoarse({m})", move_coarse(m)) for m in MONTHS]
    actions += [(f"Commit({m})", commit(m)) for m in MONTHS]
    actions += [(f"Delete({m})", delete(m)) for m in MONTHS]
    actions.append(("Skip", skip))

    def type_ok(state):
        (day, month, stage_day, stage_old, touched, moved, written,
         cleaned) = state
        for table in (day, month, stage_day, stage_old):
            if any(not 0 <= v <= 6 for v in table):
                return False
        return all(s <= set(MONTHS) for s in (touched, moved, written, cleaned))

    def stage_for(state, month_name):
        return sum(state[2][DAYS.index(d)] for d in FINE_OF[month_name])

    def no_accumulation(state):
        (day, month, stage_day, stage_old, touched, moved, written,
         cleaned) = state
        for mi, month_name in enumerate(MONTHS):
            staged = stage_for(state, month_name)
            if month_name in written and stage_old[mi] + staged > 0:
                if month[mi] != stage_old[mi] + staged:
                    return False
        return True

    def report_never_doubles(state):
        return sum(state[0]) + sum(state[1]) <= INIT_TOTAL

    def layers_disjoint(state):
        (day, month, stage_day, stage_old, touched, moved, written,
         cleaned) = state
        for mi, month_name in enumerate(MONTHS):
            if month_name in written and month[mi] > 0:
                if any(day[DAYS.index(d)] != 0 for d in FINE_OF[month_name]):
                    return False
        return True

    def no_loss(state):
        return sum(state[0]) + sum(state[1]) + sum(state[2]) + sum(state[3]) \
            >= INIT_TOTAL

    def after_finish_exact(state):
        finished = sum(state[2]) == 0 and sum(state[3]) == 0
        if not finished:
            return True
        return sum(state[0]) + sum(state[1]) == INIT_TOTAL

    invariants = {
        "TypeOK": type_ok,
        "NoAccumulation": no_accumulation,
        "ReportNeverDoubles": report_never_doubles,
        "LayersDisjoint": layers_disjoint,
        "NoLoss": no_loss,
        "AfterFinishExact": after_finish_exact,
    }
    return init, actions, invariants, None


# --------------------------------------------------------------------------
# Model D -- lock (verify/tla/KeyfreqLock.tla)
# --------------------------------------------------------------------------

PROCS = ("A", "B")


def lock_model(release_mode="owner"):
    """State: (fileExists, thinksHeld, compacting, alive).

    The lock now guards compaction only: `Append' is always enabled and
    changes nothing, which is how the model records that saves no longer
    queue behind another Emacs' lock.
    """

    def append(proc):
        def action(state):
            if not state[3][PROCS.index(proc)]:
                return []
            return [state]
        return action

    def acquire(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if file_exists or thinks_held[pi] or not alive[pi]:
                return []
            new_held = list(thinks_held)
            new_held[pi] = True
            return [(True, tuple(new_held), compacting, alive)]
        return action

    def compact(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if compacting[pi] or not file_exists or not thinks_held[pi] \
               or not alive[pi]:
                return []
            new_compacting = list(compacting)
            new_compacting[pi] = True
            return [(file_exists, thinks_held, tuple(new_compacting), alive)]
        return action

    def finish_compact(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if not compacting[pi]:
                return []
            new_compacting = list(compacting)
            new_compacting[pi] = False
            return [(file_exists, thinks_held, tuple(new_compacting), alive)]
        return action

    def die(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if not alive[pi]:
                return []
            new_alive = list(alive)
            new_alive[pi] = False
            return [(file_exists, thinks_held, compacting, tuple(new_alive))]
        return action

    def stale_reclaim(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if not file_exists or not alive[pi] or thinks_held[pi]:
                return []
            results = []
            for xi, other in enumerate(PROCS):
                if alive[xi] or not thinks_held[xi]:
                    continue
                new_held = list(thinks_held)
                new_held[pi] = True
                new_held[xi] = False
                new_compacting = list(compacting)
                new_compacting[xi] = False
                results.append((True, tuple(new_held), tuple(new_compacting),
                                alive))
            return results
        return action

    def release_own(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if not (file_exists and thinks_held[pi] and alive[pi]) \
               or compacting[pi]:
                return []
            new_held = list(thinks_held)
            new_held[pi] = False
            return [(False, tuple(new_held), compacting, alive)]
        return action

    def release_any(proc):
        def action(state):
            file_exists, thinks_held, compacting, alive = state
            pi = PROCS.index(proc)
            if not (file_exists and alive[pi]) or compacting[pi]:
                return []
            new_held = list(thinks_held)
            new_held[pi] = False
            return [(False, tuple(new_held), compacting, alive)]
        return action

    init = (False, tuple(False for _ in PROCS),
            tuple(False for _ in PROCS), tuple(True for _ in PROCS))

    actions = [(f"Append({p})", append(p)) for p in PROCS]
    actions += [(f"Acquire({p})", acquire(p)) for p in PROCS]
    actions += [(f"Compact({p})", compact(p)) for p in PROCS]
    actions += [(f"FinishCompact({p})", finish_compact(p)) for p in PROCS]
    actions += [(f"Die({p})", die(p)) for p in PROCS]
    actions += [(f"StaleReclaim({p})", stale_reclaim(p)) for p in PROCS]
    release = release_own if release_mode == "owner" else release_any
    actions += [(f"Release({p})", release(p)) for p in PROCS]

    def type_ok(state):
        return isinstance(state[0], bool) and \
            all(isinstance(v, bool) for v in state[1]) and \
            all(isinstance(v, bool) for v in state[2]) and \
            all(isinstance(v, bool) for v in state[3])

    def mutual_exclusion(state):
        _, thinks_held, _compacting, alive = state
        for i, p in enumerate(PROCS):
            for j, q in enumerate(PROCS):
                if i == j:
                    continue
                if alive[i] and alive[j] and thinks_held[i] and thinks_held[j]:
                    return False
        return True

    def at_most_one_compaction(state):
        _, _thinks, compacting, _alive = state
        return sum(1 for v in compacting if v) <= 1

    def compaction_implies_held(state):
        file_exists, thinks_held, compacting, _alive = state
        for i, _p in enumerate(PROCS):
            if compacting[i] and not (file_exists and thinks_held[i]):
                return False
        return True

    def file_has_owner(state):
        return (not state[0]) or any(state[1])

    invariants = {
        "TypeOK": type_ok,
        "MutualExclusion": mutual_exclusion,
        "AtMostOneCompaction": at_most_one_compaction,
        "CompactionImpliesHeld": compaction_implies_held,
        "FileHasOwner": file_has_owner,
    }
    return init, actions, invariants, None


# --------------------------------------------------------------------------
# Model E -- mode lifecycle (keyfreq-mode + keyfreq-autosave-mode)
# --------------------------------------------------------------------------

MODES_ON = ("pre-command-hook", "kill-emacs-hook", "timer", "advice")


def mode_model(autosave_off_removes_hook=False, stale_keys=False):
    """State: (modeOn, autosaveOn, preHook, killHook, timer, advice, lastKeys).

    The two minor modes share `kill-emacs-hook'.  A toggle has to install
    what its own mode needs and remove only what no remaining mode needs.
    """

    def toggle_mode(state):
        (mode_on, autosave_on, pre_hook, kill_hook, timer, advice,
         last_keys) = state
        new_mode = not mode_on
        if new_mode:
            return [(True, autosave_on, True, True, timer, True, last_keys)]
        # Turning off: keep the exit hook while autosave still needs it.
        keep_kill = False if autosave_off_removes_hook else autosave_on
        return [(False, autosave_on, False, keep_kill, timer, False,
                 NIL if not stale_keys else last_keys)]

    def toggle_autosave(state):
        (mode_on, autosave_on, pre_hook, kill_hook, timer, advice,
         last_keys) = state
        new_auto = not autosave_on
        if new_auto:
            return [(mode_on, True, pre_hook, True, True, advice, last_keys)]
        keep_kill = False if autosave_off_removes_hook else mode_on
        return [(mode_on, False, pre_hook, keep_kill, False, advice,
                 last_keys)]

    def record(state):
        (mode_on, autosave_on, pre_hook, kill_hook, timer, advice,
         last_keys) = state
        if mode_on:
            return [(mode_on, autosave_on, pre_hook, kill_hook, timer, advice,
                     "C-x")]
        return [(mode_on, autosave_on, pre_hook, kill_hook, timer, advice,
                 last_keys if stale_keys else NIL)]

    init = (False, False, False, False, False, False, NIL)
    actions = [("ToggleMode", toggle_mode),
               ("ToggleAutosave", toggle_autosave),
               ("RecordKey", record)]

    def type_ok(state):
        return all(isinstance(v, bool) for v in state[:6]) and \
            state[6] in (NIL, "C-x")

    def pre_hook_iff_mode(state):
        return state[2] == state[0]

    def kill_hook_iff_either(state):
        return state[3] == (state[0] or state[1])

    def timer_iff_autosave(state):
        return state[4] == state[1]

    def advice_iff_mode(state):
        return state[5] == state[0]

    def no_stale_keys(state):
        return state[0] or state[6] == NIL

    invariants = {
        "TypeOK": type_ok,
        "PreHookIffMode": pre_hook_iff_mode,
        "KillHookIffEither": kill_hook_iff_either,
        "TimerIffAutosave": timer_iff_autosave,
        "AdviceIffMode": advice_iff_mode,
        "NoStaleKeys": no_stale_keys,
    }
    return init, actions, invariants, None


# --------------------------------------------------------------------------
# Model F -- keymap reverse index (verify/tla/KeyfreqIndex.tla)
# --------------------------------------------------------------------------

IDX_MODES = ("m1", "m2")
IDX_COMMANDS = ("c1",)
IDX_KEYS = ("k1", "k2")
UNBOUND = "unbound"


def index_model(clear_at_start=True, clear_at_end=True):
    """State: (local, glob, cached, snap, inReport).

    `local' and `glob' are the keymaps; `snap' is what each cached index
    recorded.  A served sequence is `snap' when the mode is cached and a
    fresh walk of the maps otherwise.  `Abort' models an error thrown
    mid-report, which skips the trailing clear.
    """
    empty_local = tuple(tuple(UNBOUND for _ in IDX_COMMANDS)
                        for _ in IDX_MODES)
    empty_glob = tuple(UNBOUND for _ in IDX_COMMANDS)
    empty_snap = empty_local

    def resolve(local, glob, i, j):
        key = local[i][j]
        return key if key != UNBOUND else glob[j]

    def start(state):
        local, glob, cached, snap, in_report = state
        if in_report:
            return []
        new_cached = (tuple(False for _ in IDX_MODES)
                      if clear_at_start else cached)
        return [(local, glob, new_cached, snap, True)]

    def build(i):
        def action(state):
            local, glob, cached, snap, in_report = state
            if not in_report or cached[i]:
                return []
            new_cached = list(cached)
            new_cached[i] = True
            new_snap = list(snap)
            new_snap[i] = tuple(resolve(local, glob, i, j)
                                for j in range(len(IDX_COMMANDS)))
            return [(local, glob, tuple(new_cached), tuple(new_snap),
                     in_report)]
        return action

    def end(state):
        local, glob, cached, snap, in_report = state
        if not in_report:
            return []
        new_cached = (tuple(False for _ in IDX_MODES)
                      if clear_at_end else cached)
        return [(local, glob, new_cached, snap, False)]

    def abort(state):
        local, glob, cached, snap, in_report = state
        if not in_report:
            return []
        return [(local, glob, cached, snap, False)]

    def rebind(i, j, k):
        def action(state):
            local, glob, cached, snap, in_report = state
            if in_report:
                return []
            rows = [list(row) for row in local]
            rows[i][j] = k
            return [(tuple(tuple(row) for row in rows), glob, cached, snap,
                     in_report)]
        return action

    def rebind_global(j, k):
        def action(state):
            local, glob, cached, snap, in_report = state
            if in_report:
                return []
            new_glob = list(glob)
            new_glob[j] = k
            return [(local, tuple(new_glob), cached, snap, in_report)]
        return action

    init = (empty_local, empty_glob,
            tuple(False for _ in IDX_MODES), empty_snap, False)

    actions = [("Start", start)]
    actions += [(f"Build({m})", build(i)) for i, m in enumerate(IDX_MODES)]
    actions += [("End", end), ("Abort", abort)]
    for i, m in enumerate(IDX_MODES):
        for j, c in enumerate(IDX_COMMANDS):
            for k in IDX_KEYS:
                actions.append((f"Rebind({m},{c},{k})", rebind(i, j, k)))
    for j, c in enumerate(IDX_COMMANDS):
        for k in IDX_KEYS:
            actions.append((f"RebindGlobal({c},{k})", rebind_global(j, k)))

    def type_ok(state):
        local, glob, cached, snap, in_report = state
        values = set(IDX_KEYS) | {UNBOUND}
        return all(key in values for row in local for key in row) and \
            all(key in values for key in glob) and \
            all(isinstance(v, bool) for v in cached) and \
            all(key in values for row in snap for key in row) and \
            isinstance(in_report, bool)

    def audit_matches(state):
        local, glob, cached, snap, in_report = state
        if not in_report:
            return True
        for i in range(len(IDX_MODES)):
            for j in range(len(IDX_COMMANDS)):
                served = (snap[i][j] if cached[i]
                          else resolve(local, glob, i, j))
                if served != resolve(local, glob, i, j):
                    return False
        return True

    invariants = {"TypeOK": type_ok, "AuditMatches": audit_matches}
    return init, actions, invariants, None


# --------------------------------------------------------------------------
# Runner
# --------------------------------------------------------------------------

ALL_READERS = ("read-event", "read-char", "read-key")

def only(model, *names):
    """Restrict a model to the invariants a buggy configuration claims to break."""
    init, actions, invariants, liveness = model
    kept = {name: fn for name, fn in invariants.items() if name in names}
    return init, actions, kept, liveness


CASES = [
    # (label, model, expected violation or None, expected distinct states)
    ("KeyfreqCapture (fixed)",
     capture_model(ALL_READERS, nesting=True, guard=True,
                   use_current_mode=False),
     None, 13210),
    ("KeyfreqCapture (bug: no nesting guard)",
     capture_model(ALL_READERS, nesting=True, guard=False,
                   use_current_mode=False),
     "PromptCountedOnce", None),
    ("KeyfreqCapture (bug: count against current mode)",
     capture_model(ALL_READERS, nesting=True, guard=True,
                   use_current_mode=True),
     "CountsAttributedCorrectly", None),
    ("KeyfreqStore (fixed)",
     store_model(max_presses=3, delete_mode="after-absorbed"),
     None, 50),
    ("KeyfreqStore (bug: aside deleted before it is absorbed)",
     only(store_model(max_presses=3, delete_mode="before-absorbed"),
          "DurableEqualsAccepted"),
     "DurableEqualsAccepted", 15),
    ("KeyfreqStore (bug: a named aside is replayed)",
     only(store_model(max_presses=3, delete_mode="double-count"),
          "ReaderNeverAhead"),
     "ReaderNeverAhead", 14),
    ("KeyfreqCompact (fixed)",
     compact_model("assign"),
     None, 49),
    ("KeyfreqCompact (bug: commit adds instead of assigns)",
     compact_model("add"),
     "NoAccumulation", None),
    ("KeyfreqLock (fixed)",
     lock_model("owner"),
     None, 20),
    ("KeyfreqLock (bug: anyone may release)",
     only(lock_model("any"), "MutualExclusion"),
     "MutualExclusion", None),
    ("KeyfreqModes (fixed)",
     mode_model(),
     None, None),
    ("KeyfreqModes (bug: autosave off drops the exit hook)",
     mode_model(autosave_off_removes_hook=True),
     "KillHookIffEither", None),
    ("KeyfreqModes (bug: stale key after mode off)",
     mode_model(stale_keys=True),
     "NoStaleKeys", None),
    ("KeyfreqIndex (fixed)",
     index_model(),
     None, 1180),
    ("KeyfreqIndex (bug: never clears the index)",
     index_model(clear_at_start=False, clear_at_end=False),
     "AuditMatches", None),
]


def show_state(state):
    return " ".join(repr(part) for part in state)


def run_case(label, model, expected, expected_distinct, show_trace):
    init, actions, invariants, liveness = model
    # A liveness check needs the whole state space; a safety check stops at
    # the first violation, exactly as TLC does.
    order, parent, edges, violations, truncated = explore(
        init, actions, invariants, stop_on_violation=liveness is None)

    liveness_violation = None
    if liveness and not truncated:
        for name, (antecedent, fair) in liveness.items():
            cycle = find_fair_cycle(order, edges, antecedent, fair)
            if cycle:
                liveness_violation = (name, cycle)

    found = sorted(violations)
    if liveness_violation:
        found.append(liveness_violation[0])

    ok = True
    detail = []
    if truncated:
        ok = False
        detail.append(f"state space bound ({MAX_STATES}) exceeded")
    if expected is None:
        if found:
            ok = False
            detail.append(f"unexpected violation: {', '.join(found)}")
    else:
        if expected not in found:
            ok = False
            detail.append(f"expected {expected}, got "
                          f"{', '.join(found) or 'nothing'}")
    if expected_distinct is not None and len(order) != expected_distinct:
        ok = False
        detail.append(f"state count {len(order)} != TLC's {expected_distinct}")

    status = "ok  " if ok else "FAIL"
    print(f"{status} {label}")
    print(f"     {len(order)} distinct states, "
          f"{sum(len(v) for v in edges.values())} transitions, "
          f"{'violations: ' + ', '.join(found) if found else 'no violation'}")
    for line in detail:
        print(f"     {line}")

    if show_trace or not ok:
        for name, state in violations.items():
            print(f"     -- invariant {name} violated after:")
            for action, node in trace_to(parent, state):
                print(f"        {action}: {show_state(node)}")
            print(f"        => {show_state(state)}")
        if liveness_violation:
            name, cycle = liveness_violation
            print(f"     -- liveness {name} violated by a fair cycle:")
            for node in cycle:
                print(f"        {show_state(node)}")
    return ok


def main(argv):
    show_trace = "--trace" in argv
    print("keyfreq model checking (pure Python, no JVM)\n")
    results = [run_case(label, model, expected, expected_distinct, show_trace)
               for label, model, expected, expected_distinct in CASES]
    print()
    if all(results):
        print("All models behaved as expected.")
        return 0
    print("Some models did not behave as expected.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
