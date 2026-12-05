---- MODULE KeyfreqStore ----
\* The save-transaction state machine.
\*
\* Memory holds deltas (`mem', `keysMem').  A save has two durable layers:
\* today's archive (`day', `keyday'), which is authoritative, and the
\* cumulative rollup (`rollup', `keyfile'), which is a materialised view.
\* The order matters: archive first, rollup second.  If the rollup write
\* fails, the deltas are already safe in the archive, so memory can be
\* cleared and the rollup marked dirty (`keyfreq--rollup-dirty').
\*
\* The model checks:
\*
\*   ArchiveComplete      every accepted press is either pending or archived
\*   CleanRollupExact     a clean rollup equals the archive
\*   RollupNotAhead       the rollup never runs ahead of the archive
\*   DirtyIsRepaired      a dirty rollup is eventually rebuilt, even when
\*                        nothing new has been counted
\*
\* `RepairEnabled = FALSE' models the old `keyfreq--nothing-to-save-p',
\* which skipped the save while the rollup was dirty and starved the repair.

EXTENDS Naturals, TLC

CONSTANTS MaxPresses, RollupFails, RepairEnabled

VARIABLES accepted, mem, keysMem, rollup, day, keyfile, keyday, dirty

vars == <<accepted, mem, keysMem, rollup, day, keyfile, keyday, dirty>>

TypeOK ==
  /\ accepted \in 0..MaxPresses
  /\ mem \in 0..MaxPresses
  /\ keysMem \in 0..MaxPresses
  /\ rollup \in 0..MaxPresses
  /\ day \in 0..MaxPresses
  /\ keyfile \in 0..MaxPresses
  /\ keyday \in 0..MaxPresses
  /\ dirty \in BOOLEAN

Init ==
  /\ accepted = 0
  /\ mem = 0
  /\ keysMem = 0
  /\ rollup = 0
  /\ day = 0
  /\ keyfile = 0
  /\ keyday = 0
  /\ dirty = FALSE

\* One command invocation reaches the in-memory table.
Press ==
  /\ accepted < MaxPresses
  /\ accepted' = accepted + 1
  /\ mem' = mem + 1
  /\ keysMem' = keysMem + 1
  /\ UNCHANGED <<rollup, day, keyfile, keyday, dirty>>

\* A save takes the lock, writes the archive and then the rollup.  Only
\* the rollup write can fail, and only after the archive is durable.
Save ==
  /\ mem > 0
  /\ day' = day + mem
  /\ keyday' = keyday + keysMem
  /\ keyfile' = keyfile + keysMem
  /\ mem' = 0
  /\ keysMem' = 0
  /\ IF RollupFails
     THEN /\ rollup' = rollup
          /\ dirty' = TRUE
     ELSE /\ rollup' = rollup + mem
          /\ dirty' = FALSE
  /\ UNCHANGED accepted

\* Rebuilding the rollup from the archives.  This is what a save does
\* before writing new deltas, and what an idle save has to do as well.
Repair ==
  /\ RepairEnabled
  /\ dirty
  /\ mem = 0
  /\ keysMem = 0
  /\ rollup' = day
  /\ dirty' = FALSE
  /\ UNCHANGED <<accepted, mem, keysMem, day, keyfile, keyday>>

\* The autosave tick that finds nothing worth writing.
Skip == UNCHANGED vars

Next == Press \/ Save \/ Repair \/ Skip

Spec == Init /\ [][Next]_vars
        /\ WF_vars(Press) /\ WF_vars(Save) /\ WF_vars(Repair)

\* Every accepted press is either still in memory or in today's archive.
ArchiveComplete == day + mem = accepted
KeyArchiveComplete == keyday + keysMem = accepted

\* A clean rollup is exactly the archive.
CleanRollupExact == dirty = FALSE => rollup = day

\* The rollup is a view of the archive, never ahead of it.
RollupNotAhead == rollup <= day
KeyRollupExact == keyfile = keyday

\* The defect: after a failed rollup write, an idle save must still repair.
DirtyIsRepaired == (dirty = TRUE) ~> (dirty = FALSE)

====
