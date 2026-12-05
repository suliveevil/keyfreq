---- MODULE KeyfreqLock ----
\* The lock state machine, after the lock was narrowed to compaction.
\*
\* Every save appends to the log without the lock: O_APPEND writes from two
\* Emacsen interleave at line granularity and no record is lost.  The lock
\* guards exactly one thing -- the compaction that renames the log and
\* rewrites the snapshot -- because two compactors would both try to absorb
\* the same aside file.
\*
\* The protocol is unchanged where it matters:
\*
\*     create the lock file atomically (O_EXCL),
\*     write our PID and its start time next to it,
\*     if the PID is live and foreign, treat the lock as held,
\*     if the PID is dead -- or its start time differs, i.e. the PID was
\*     reused -- reclaim the stale lock,
\*     release by deleting it, and only the owner may do so.
\*
\* The model checks:
\*
\*   MutualExclusion       two live processes never both hold the lock
\*   AtMostOneCompaction   two processes never compact at the same time
\*   CompactionImpliesHeld compaction only runs under the lock it claims
\*   FileHasOwner          a lock file always has an owner behind it
\*
\* `ReleaseMode = "any"' is the old behaviour: a process that failed to
\* claim could still delete the winner's file, after which a third process
\* claimed a lock that was still logically held.

EXTENDS Naturals, TLC

CONSTANTS ReleaseMode

P == {"A", "B"}

VARIABLES fileExists, thinksHeld, compacting, alive

vars == <<fileExists, thinksHeld, compacting, alive>>

TypeOK ==
  /\ fileExists \in BOOLEAN
  /\ thinksHeld \in [P -> BOOLEAN]
  /\ compacting \in [P -> BOOLEAN]
  /\ alive \in [P -> BOOLEAN]

Init ==
  /\ fileExists = FALSE
  /\ thinksHeld = [p \in P |-> FALSE]
  /\ compacting = [p \in P |-> FALSE]
  /\ alive = [p \in P |-> TRUE]

\* A save appends to the log and never touches the lock.
Append(p) ==
  /\ alive[p]
  /\ UNCHANGED vars

\* Claim the lock: only possible when the file is absent.
Acquire(p) ==
  /\ ~fileExists
  /\ ~thinksHeld[p]
  /\ alive[p]
  /\ fileExists' = TRUE
  /\ thinksHeld' = [thinksHeld EXCEPT ![p] = TRUE]
  /\ UNCHANGED <<compacting, alive>>

\* A live process starts a compaction, which is the only locked section.
Compact(p) ==
  /\ ~compacting[p]
  /\ fileExists
  /\ thinksHeld[p]
  /\ alive[p]
  /\ compacting' = [compacting EXCEPT ![p] = TRUE]
  /\ UNCHANGED <<fileExists, thinksHeld, alive>>

\* A compaction finishes.  The lock is still held; the owner releases it
\* separately, exactly as the code's `unwind-protect' does.
FinishCompact(p) ==
  /\ compacting[p]
  /\ compacting' = [compacting EXCEPT ![p] = FALSE]
  /\ UNCHANGED <<fileExists, thinksHeld, alive>>

\* A process dies while holding the lock; the file stays behind.
Die(p) ==
  /\ alive[p]
  /\ alive' = [alive EXCEPT ![p] = FALSE]
  /\ UNCHANGED <<fileExists, thinksHeld, compacting>>

\* Recover a lock whose recorded PID is dead.
StaleReclaim(p) ==
  /\ fileExists
  /\ alive[p]
  /\ ~thinksHeld[p]
  /\ \E x \in P:
       /\ alive[x] = FALSE
       /\ thinksHeld[x]
       /\ fileExists' = TRUE
       /\ thinksHeld' = [thinksHeld EXCEPT ![p] = TRUE, ![x] = FALSE]
       /\ compacting' = [compacting EXCEPT ![x] = FALSE]
       /\ UNCHANGED alive

\* Correct release: only the owner, and only while it still believes it
\* holds the lock.
ReleaseOwn(p) ==
  /\ fileExists
  /\ thinksHeld[p]
  /\ alive[p]
  /\ ~compacting[p]
  /\ fileExists' = FALSE
  /\ thinksHeld' = [thinksHeld EXCEPT ![p] = FALSE]
  /\ UNCHANGED <<compacting, alive>>

\* The defect: any live process may delete the lock file, even when the
\* lock belongs to someone else.
ReleaseAny(p) ==
  /\ fileExists
  /\ alive[p]
  /\ ~compacting[p]
  /\ fileExists' = FALSE
  /\ thinksHeld' = [thinksHeld EXCEPT ![p] = FALSE]
  /\ UNCHANGED <<compacting, alive>>

Next ==
  \/ \E p \in P: Append(p)
  \/ \E p \in P: Acquire(p)
  \/ \E p \in P: Compact(p)
  \/ \E p \in P: FinishCompact(p)
  \/ \E p \in P: Die(p)
  \/ \E p \in P: StaleReclaim(p)
  \/ IF ReleaseMode = "owner"
     THEN \E p \in P: ReleaseOwn(p)
     ELSE \E p \in P: ReleaseAny(p)

Spec == Init /\ [][Next]_vars

MutualExclusion ==
  \A p, q \in P:
    (p # q /\ alive[p] /\ alive[q]) => ~(thinksHeld[p] /\ thinksHeld[q])

AtMostOneCompaction ==
  \A p, q \in P: (p # q) => ~(compacting[p] /\ compacting[q])

CompactionImpliesHeld ==
  \A p \in P: compacting[p] => (fileExists /\ thinksHeld[p])

FileHasOwner ==
  fileExists => \E p \in P: thinksHeld[p]

====
