---- MODULE KeyfreqIndex ----
\* The keymap reverse index, audited.
\*
\* `keyfreq--where-is-string' used to ask `where-is-internal' once per
\* (mode, command) pair, and `where-is-internal' walks the whole keymap
\* every time.  The report now builds one index per keymap -- COMMAND ->
\* key sequence -- and resolves a pair by walking
\*
\*     the mode's own keymap, then its `keymap-parent' chain,
\*     then `global-map',
\*
\* which is the order `where-is-internal' searches.  An entry found in a
\* nearer keymap shadows the same command in a farther one; a command that
\* no keymap binds has no sequence at all.
\*
\* The index is a cache, and a cache over mutable state is where reports
\* go wrong.  Two things make it safe:
\*
\*   the cache is discarded at the start of every report, so nothing a
\*   previous run recorded can be served to this one;
\*   within one report nothing rebinds a key -- the report is synchronous
\*   and Emacs runs no user command in the middle of it.
\*
\* The model checks the audit invariant
\*
\*   AuditMatches   every served sequence equals a fresh walk of the maps
\*
\* and it shows what each half of the discipline buys:
\*
\*   KeyfreqIndex.cfg          clear at start and end, no mid-report rebind
\*                             -- AuditMatches holds
\*   KeyfreqIndex-bug.cfg      never clears, so a key rebound between two
\*                             reports is served the preremap sequence
\*                             -- AuditMatches is violated
\*
\* `Abort' models an error thrown mid-report: the trailing clear never
\* runs and the cache survives, which is harmless only because the next
\* Start clears it anyway.

EXTENDS Naturals, TLC

CONSTANTS Modes, Commands, Keys,
          ClearAtStart, ClearAtEnd

NONE == "unbound"
Values == Keys \cup {NONE}

VARIABLES local, glob, cached, snap, inReport

vars == <<local, glob, cached, snap, inReport>>

TypeOK ==
  /\ local \in [Modes -> [Commands -> Values]]
  /\ glob \in [Commands -> Values]
  /\ cached \in [Modes -> BOOLEAN]
  /\ snap \in [Modes -> [Commands -> Values]]
  /\ inReport \in BOOLEAN

Init ==
  /\ local = [m \in Modes |-> [c \in Commands |-> NONE]]
  /\ glob = [c \in Commands |-> NONE]
  /\ cached = [m \in Modes |-> FALSE]
  /\ snap = [m \in Modes |-> [c \in Commands |-> NONE]]
  /\ inReport = FALSE

\* The fresh answer: nearest keymap that binds the command wins.
Resolve(m, c) ==
  IF local[m][c] # NONE THEN local[m][c] ELSE glob[c]

\* What a report actually prints.
Served(m, c) ==
  IF cached[m] THEN snap[m][c] ELSE Resolve(m, c)

\* A report starts.  The shipped code drops every index here.
Start ==
  /\ ~inReport
  /\ inReport' = TRUE
  /\ cached' = IF ClearAtStart
               THEN [m \in Modes |-> FALSE]
               ELSE cached
  /\ UNCHANGED <<local, glob, snap>>

\* First lookup for a mode: build its index from the maps as they are now.
Build(m) ==
  /\ inReport
  /\ ~cached[m]
  /\ cached' = [cached EXCEPT ![m] = TRUE]
  /\ snap' = [snap EXCEPT ![m] = [c \in Commands |-> Resolve(m, c)]]
  /\ UNCHANGED <<local, glob, inReport>>

\* A report ends normally.
End ==
  /\ inReport
  /\ inReport' = FALSE
  /\ cached' = IF ClearAtEnd THEN [m \in Modes |-> FALSE] ELSE cached
  /\ UNCHANGED <<local, glob, snap>>

\* A report throws, so the trailing clear is skipped.
Abort ==
  /\ inReport
  /\ inReport' = FALSE
  /\ UNCHANGED <<local, glob, cached, snap>>

\* Rebinding happens between reports, not during one: a report is
\* synchronous Emacs Lisp and no user command runs inside it.
Rebind(m, c, k) ==
  /\ ~inReport
  /\ local' = [local EXCEPT ![m][c] = k]
  /\ UNCHANGED <<glob, cached, snap, inReport>>

RebindGlobal(c, k) ==
  /\ ~inReport
  /\ glob' = [glob EXCEPT ![c] = k]
  /\ UNCHANGED <<local, cached, snap, inReport>>

Next ==
  \/ Start
  \/ \E m \in Modes : Build(m)
  \/ End
  \/ Abort
  \/ \E m \in Modes, c \in Commands, k \in Keys : Rebind(m, c, k)
  \/ \E c \in Commands, k \in Keys : RebindGlobal(c, k)

Spec == Init /\ [][Next]_vars

\* Every printed sequence is what a fresh walk would print.  Only reports
\* print, so the audit is scoped to a running report: an `Abort' may leave
\* a stale cache behind, and that is harmless exactly as long as nothing
\* reads it before the next Start clears it.
AuditMatches ==
  inReport => \A m \in Modes, c \in Commands : Served(m, c) = Resolve(m, c)

====