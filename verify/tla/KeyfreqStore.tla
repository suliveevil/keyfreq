---- MODULE KeyfreqStore ----
\* The append-only log plus snapshot state machine.
\*
\* Every save appends one record to the log.  The snapshot is a
\* materialised view written only by compaction, which (1) renames the
\* live log to `<log>.compacting-<stamp>', (2) writes a snapshot whose
\* header names that aside file, and (3) deletes the aside.
\*
\* Reading is snapshot + replay(live log) + replay(aside), except that an
\* aside already named in the snapshot header is deleted, not replayed:
\* its counters are in the snapshot, so replaying it would double them.
\*
\* The model checks:
\*
\*   DurableEqualsAccepted  snapshot + live log + unabsorbed aside + memory
\*                          holds every accepted press, at every point,
\*                          including the window between the rename and the
\*                          snapshot write
\*   ArchiveComplete        every saved press is in the daily view
\*   ArchiveNotAhead        a view never counts more than was pressed
\*   SnapshotNotAhead       the snapshot never counts more than was pressed
\*
\* `DeleteMode = "before-absorbed"' models the old compaction, which
\* deleted the log before the snapshot had absorbed it: the counters are
\* gone from the only file a reader can see.  `DoubleCountRead' models a
\* reader that replays a named aside on top of the snapshot.

EXTENDS Naturals, TLC

CONSTANTS MaxPresses, DeleteMode

VARIABLES accepted, mem, log, snapshot, day, aside, named

vars == <<accepted, mem, log, snapshot, day, aside, named>>

TypeOK ==
  /\ accepted \in 0..MaxPresses
  /\ mem \in 0..MaxPresses
  /\ log \in 0..MaxPresses
  /\ snapshot \in 0..MaxPresses
  /\ day \in 0..MaxPresses
  /\ aside \in 0..MaxPresses
  /\ named \in BOOLEAN

Init ==
  /\ accepted = 0
  /\ mem = 0
  /\ log = 0
  /\ snapshot = 0
  /\ day = 0
  /\ aside = 0
  /\ named = FALSE

\* One command invocation reaches the in-memory table.
Press ==
  /\ accepted < MaxPresses
  /\ accepted' = accepted + 1
  /\ mem' = mem + 1
  /\ UNCHANGED <<log, snapshot, day, aside, named>>

\* A save: one append, then the additive daily views.  A failed view
\* cannot lose anything, because the log already holds the record.
Save ==
  /\ mem > 0
  /\ log' = log + mem
  /\ day' = day + mem
  /\ mem' = 0
  /\ UNCHANGED <<accepted, snapshot, aside, named>>

\* Compaction step 1: the live log becomes an aside file.  Nothing has
\* absorbed it yet, so a reader still has to replay it.
CompactRename ==
  /\ log > 0
  /\ aside = 0
  /\ ~named
  /\ aside' = log
  /\ log' = 0
  /\ UNCHANGED <<accepted, mem, snapshot, day, named>>

\* Compaction step 2: the snapshot absorbs the aside and names it.
CompactSnapshot ==
  /\ aside > 0
  /\ ~named
  /\ snapshot' = snapshot + aside
  /\ named' = TRUE
  /\ UNCHANGED <<accepted, mem, log, day, aside>>

\* Compaction step 3: the absorbed aside is deleted.
CompactCleanup ==
  /\ aside > 0
  /\ \/ named
     \/ DeleteMode = "before-absorbed"
  /\ aside' = 0
  /\ named' = FALSE
  /\ UNCHANGED <<accepted, mem, log, snapshot, day>>

Skip == UNCHANGED vars

Next == Press \/ Save \/ CompactRename \/ CompactSnapshot
        \/ CompactCleanup \/ Skip

Spec == Init /\ [][Next]_vars

\* A reader sees the snapshot, the live log, and any aside the snapshot
\* does not name.  That view plus memory is every accepted press.
DurableEqualsAccepted ==
  snapshot + log + (IF named THEN 0 ELSE aside) + mem = accepted

ArchiveComplete == day + mem = accepted

ArchiveNotAhead == day <= accepted

SnapshotNotAhead == snapshot <= accepted

\* The defect the reader must refuse: a named aside replayed on top of
\* the snapshot that already absorbed it.
Reader == snapshot + log + (IF DeleteMode = "double-count" THEN aside ELSE 0)

ReaderNeverAhead == Reader <= accepted - mem

====
