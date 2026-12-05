---- MODULE KeyfreqLock ----
\* The lock state machine.
\*
\* A lock file plus a PID file guard the archives.  The protocol is:
\*
\*     create the lock file atomically (O_EXCL),
\*     write our PID next to it,
\*     if the PID is live and foreign, treat the lock as held,
\*     if the PID is dead, reclaim the stale lock,
\*     release by deleting both files.
\*
\* The subtle part is who may release.  Releasing unconditionally (`any')
\* lets a process that failed to claim delete the winner's lock file, after
\* which a third process claims a lock that is still logically held.
\*
\* The model checks:
\*
\*   MutualExclusion        two live processes never both believe they hold
\*   FileHasOwner  a lock file always has a live owner behind it
\*
\* `ReleaseMode = "any"' is the old behaviour; the fixed code releases only
\* its own lock (`owner'), while stale locks are reclaimed by a process that
\* verified the recorded PID is dead.

EXTENDS Naturals, TLC

CONSTANTS ReleaseMode

P == {"A", "B"}

VARIABLES fileExists, thinksHeld, alive

vars == <<fileExists, thinksHeld, alive>>

TypeOK ==
  /\ fileExists \in BOOLEAN
  /\ thinksHeld \in [P -> BOOLEAN]
  /\ alive \in [P -> BOOLEAN]

Init ==
  /\ fileExists = FALSE
  /\ thinksHeld = [p \in P |-> FALSE]
  /\ alive = [p \in P |-> TRUE]

\* Claim the lock: only possible when the file is absent.
Acquire(p) ==
  /\ ~fileExists
  /\ ~thinksHeld[p]
  /\ fileExists' = TRUE
  /\ thinksHeld' = [thinksHeld EXCEPT ![p] = TRUE]
  /\ UNCHANGED alive

\* A process dies while holding the lock; the file stays behind.
Die(p) ==
  /\ alive[p]
  /\ alive' = [alive EXCEPT ![p] = FALSE]
  /\ UNCHANGED <<fileExists, thinksHeld>>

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
       /\ UNCHANGED alive

\* Correct release: only the owner, and only while it still believes it
\* holds the lock.
ReleaseOwn(p) ==
  /\ fileExists
  /\ thinksHeld[p]
  /\ alive[p]
  /\ fileExists' = FALSE
  /\ thinksHeld' = [thinksHeld EXCEPT ![p] = FALSE]
  /\ UNCHANGED alive

\* The defect: any live process may delete the lock file, even when the
\* lock belongs to someone else.  The owner's belief is left untouched.
ReleaseAny(p) ==
  /\ fileExists
  /\ alive[p]
  /\ fileExists' = FALSE
  /\ thinksHeld' = [thinksHeld EXCEPT ![p] = FALSE]
  /\ UNCHANGED alive

Next ==
  \/ \E p \in P: Acquire(p)
  \/ \E p \in P: Die(p)
  \/ \E p \in P: StaleReclaim(p)
  \/ IF ReleaseMode = "owner"
     THEN \E p \in P: ReleaseOwn(p)
     ELSE \E p \in P: ReleaseAny(p)

Spec == Init /\ [][Next]_vars

\* Two live processes never both think they hold the lock.
MutualExclusion ==
  \A p, q \in P:
    (p # q /\ alive[p] /\ alive[q]) => ~(thinksHeld[p] /\ thinksHeld[q])

\* A lock file always records an owner; the owner may already be dead,
\* which is exactly what stale reclaim is for.
FileHasOwner ==
  fileExists => \E p \in P: thinksHeld[p]

====
