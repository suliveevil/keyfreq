---- MODULE KeyfreqCompact ----
\* The compaction state machine.
\*
\* A day archive becomes part of a month archive in three steps:
\*
\*     move the day file into the staging area,
\*     move the existing month archive next to it,
\*     write the month archive from the staged files, then delete them.
\*
\* Staging is what makes an interrupted run safe: the coarse archive is
\* written *from* the staged files (assignment, not addition), so running
\* the commit again reproduces the same counts instead of doubling them.
\*
\* The model checks:
\*
\*   NoAccumulation       a re-run of the commit does not add twice
\*   ReportNeverDoubles   the readable layers never exceed the input
\*   LayersDisjoint       no day file survives beside its month archive
\*   AfterFinishExact     once the stage is empty, every count is in one
\*                        readable layer and totals the input exactly
\*
\* `CommitMode = "add"' is the tempting bug: `month := month + old + stage'
\* instead of `month := old + stage'.  The first write looks right only
\* because the old month was moved aside; the recovery write doubles it.

EXTENDS Naturals, FiniteSets, TLC

CONSTANTS CommitMode

Days == {"d1", "d2", "d3", "d4"}
Months == {"m1", "m2"}

MonthOf(d) ==
  CASE d = "d1" -> "m1"
  []   d = "d2" -> "m1"
  []   d = "d3" -> "m2"
  []   OTHER    -> "m2"

FineOf(m) == {d \in Days : MonthOf(d) = m}

VARIABLES day, month, stageDay, stageOld, touched, moved, written, cleaned

vars == <<day, month, stageDay, stageOld, touched, moved, written, cleaned>>

TypeOK ==
  /\ day \in [Days -> 0..6]
  /\ month \in [Months -> 0..6]
  /\ stageDay \in [Days -> 0..6]
  /\ stageOld \in [Months -> 0..6]
  /\ touched \subseteq Months
  /\ moved \subseteq Months
  /\ written \subseteq Months
  /\ cleaned \subseteq Months

Init ==
  /\ day = [d \in Days |-> 1]
  /\ month = [m \in Months |-> 1]
  /\ stageDay = [d \in Days |-> 0]
  /\ stageOld = [m \in Months |-> 0]
  /\ touched = {}
  /\ moved = {}
  /\ written = {}
  /\ cleaned = {}

InitTotal == Cardinality(Days) + Cardinality(Months)

RECURSIVE SumF(_, _)
SumF(f, S) ==
  IF S = {} THEN 0
  ELSE LET x == CHOOSE y \in S: TRUE IN
       f[x] + SumF(f, S \ {x})

SumDays == SumF(day, Days)
SumMonths == SumF(month, Months)
SumStageDay == SumF(stageDay, Days)
SumStageOld == SumF(stageOld, Months)

StageFor(m) == SumF([d \in FineOf(m) |-> stageDay[d]], FineOf(m))

MoveDay(d) ==
  /\ d \in Days
  /\ day[d] > 0
  \* A month that has already been folded has no days left to move.
  /\ MonthOf(d) \notin moved
  /\ day' = [day EXCEPT ![d] = 0]
  /\ stageDay' = [stageDay EXCEPT ![d] = @ + day[d]]
  /\ touched' = touched \cup {MonthOf(d)}
  /\ UNCHANGED <<month, stageOld, moved, written, cleaned>>

MoveCoarse(m) ==
  /\ m \in Months
  /\ m \in touched
  /\ m \notin moved
  \* All day files of this month are staged before the month file is written.
  /\ \A d \in FineOf(m): day[d] = 0
  /\ stageOld' = [stageOld EXCEPT ![m] = @ + month[m]]
  /\ month' = [month EXCEPT ![m] = 0]
  /\ moved' = moved \cup {m}
  /\ UNCHANGED <<day, stageDay, touched, written, cleaned>>

Commit(m) ==
  /\ m \in moved
  /\ m \notin cleaned
  /\ month' = [month EXCEPT ![m] =
       IF CommitMode = "assign"
       THEN stageOld[m] + StageFor(m)
       ELSE month[m] + stageOld[m] + StageFor(m)]
  /\ written' = written \cup {m}
  /\ UNCHANGED <<day, stageDay, stageOld, touched, moved, cleaned>>

Delete(m) ==
  /\ m \in written
  /\ stageOld' = [stageOld EXCEPT ![m] = 0]
  /\ stageDay' = [d \in Days |-> IF MonthOf(d) = m THEN 0 ELSE stageDay[d]]
  /\ cleaned' = cleaned \cup {m}
  /\ UNCHANGED <<day, month, touched, moved, written>>

Skip == UNCHANGED vars

Next == \/ \E d \in Days: MoveDay(d)
        \/ \E m \in Months: MoveCoarse(m) \/ Commit(m) \/ Delete(m)
        \/ Skip

Spec == Init /\ [][Next]_vars

Finished == SumStageDay = 0 /\ SumStageOld = 0

NoAccumulation ==
  \A m \in Months:
    (m \in written /\ stageOld[m] + StageFor(m) > 0)
      => month[m] = stageOld[m] + StageFor(m)

ReportNeverDoubles ==
  SumDays + SumMonths <= InitTotal

\* A month archive that this run produced must not coexist with its days.
LayersDisjoint ==
  \A m \in Months:
    (m \in written /\ month[m] > 0) => \A d \in FineOf(m): day[d] = 0

NoLoss ==
  SumDays + SumMonths + SumStageDay + SumStageOld >= InitTotal

AfterFinishExact ==
  Finished => SumDays + SumMonths = InitTotal

====
