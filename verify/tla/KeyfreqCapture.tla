---- MODULE KeyfreqCapture ----
\* The capture state machine.
\*
\* A keystroke enters through `pre-command-hook', which fires *before* the
\* command runs.  The hook therefore has to remember two things from the
\* previous invocation: the keys that invoked it (`keyfreq--last-keys')
\* and the major mode of the buffer it ran in (`keyfreq--last-mode'), and
\* it has to count `real-last-command', not `this-command'.
\*
\* The model makes three claims checkable:
\*
\*   1. every command is counted exactly once, one hook firing late;
\*   2. a command is attributed to the mode it ran in, even when it
\*      switches buffers before the next hook fires;
\*   3. a key read outside the command loop (`read-event', `read-char',
\*      `read-key') yields one `keyfreq-prompt' count, no matter how many
\*      reader layers Emacs wires together.
\*
\* Constants:
\*   AdviceSet    the readers that carry `keyfreq--record-prompt'
\*   Nesting      TRUE when `read-key' is Lisp that calls `read-event'
\*                (Emacs <= 29), FALSE when it is a primitive (Emacs 30+)
\*   Guard        TRUE when the implementation suppresses the nested call
\*   UseCurrentMode TRUE models the bug of reading `major-mode' at count
\*                time instead of the remembered `last-mode'

EXTENDS Naturals, FiniteSets, TLC

CONSTANTS Modes, Commands, Keys, Readers
CONSTANTS AdviceSet, Nesting, Guard, UseCurrentMode, InitMode

VARIABLES mode, lastKeys, lastMode, lastCmd, counts, keyCounts,
          issued, counted, issuedIn, promptReads, promptCounts, recordKeys

vars == <<mode, lastKeys, lastMode, lastCmd, counts, keyCounts,
          issued, counted, issuedIn, promptReads, promptCounts, recordKeys>>

Nil == "NIL"
MaxCount == 4

TypeOK ==
  /\ mode \in Modes
  /\ lastKeys \in Keys \cup {Nil}
  /\ lastMode \in Modes \cup {Nil}
  /\ lastCmd \in Commands \cup {Nil}
  /\ counts \in [Modes -> [Commands -> 0..MaxCount]]
  /\ keyCounts \in [Modes -> [Commands -> [Keys -> 0..MaxCount]]]
  /\ issued \in 0..MaxCount
  /\ counted \in 0..MaxCount
  /\ issuedIn \in [Modes -> [Commands -> 0..MaxCount]]
  /\ promptReads \in 0..MaxCount
  /\ promptCounts \in 0..MaxCount
  /\ recordKeys \in BOOLEAN

Init ==
  /\ mode = InitMode
  /\ lastKeys = Nil
  /\ lastMode = Nil
  /\ lastCmd = Nil
  /\ counts = [m \in Modes |-> [c \in Commands |-> 0]]
  /\ keyCounts = [m \in Modes |->
                    [c \in Commands |-> [k \in Keys |-> 0]]]
  /\ issued = 0
  /\ counted = 0
  /\ issuedIn = [m \in Modes |-> [c \in Commands |-> 0]]
  /\ promptReads = 0
  /\ promptCounts = 0
  /\ recordKeys = TRUE

\* The mode the code *uses* to file the previous command.  The correct
\* implementation remembers the mode from before the command ran; reading
\* the current mode is the bug this constant switches on.
CountMode == IF UseCurrentMode THEN mode ELSE lastMode

\* One command is issued with key K.  What the hook does for the *previous*
\* command happens here, exactly as `keyfreq-pre-command-hook' does it.
Run(c, k) ==
  /\ c \in Commands
  /\ k \in Keys
  /\ issued < MaxCount
  /\ issued' = issued + 1
  /\ counted' = IF lastCmd = Nil THEN counted ELSE counted + 1
  /\ counts' =
       IF lastCmd = Nil THEN counts
       ELSE [counts EXCEPT ![CountMode][lastCmd] = @ + 1]
  /\ issuedIn' =
       IF lastCmd = Nil THEN issuedIn
       ELSE [issuedIn EXCEPT ![lastMode][lastCmd] = @ + 1]
  /\ keyCounts' =
       IF (lastCmd = Nil \/ ~recordKeys \/ lastKeys = Nil) THEN keyCounts
       ELSE [keyCounts EXCEPT ![lastMode][lastCmd][lastKeys] = @ + 1]
  /\ lastKeys' = k
  /\ lastMode' = mode
  /\ lastCmd' = c
  /\ UNCHANGED <<mode, promptReads, promptCounts, recordKeys>>

\* A command such as `find-file' that changes the buffer (and the mode)
\* after it has run.  The next hook still has to file it under the old mode.
Switch(m) ==
  /\ m \in Modes
  /\ mode' = m
  /\ UNCHANGED <<lastKeys, lastMode, lastCmd, counts, keyCounts,
                 issued, counted, issuedIn, promptReads, promptCounts,
                 recordKeys>>

\* How many `:filter-return' advices fire for one read of reader R.
AdviceFires(r) ==
  IF r = "read-key"
  THEN (IF "read-key" \in AdviceSet THEN 1 ELSE 0)
       + (IF Nesting /\ "read-event" \in AdviceSet THEN 1 ELSE 0)
  ELSE IF r \in AdviceSet THEN 1 ELSE 0

\* How many counts that read produces.  With Guard, a nested advice is
\* suppressed, so one user-visible read is one count.
AdviceCounts(r) ==
  IF Guard
  THEN (IF AdviceFires(r) > 0 THEN 1 ELSE 0)
  ELSE AdviceFires(r)

\* A key is read by a prompt, outside the command loop.
PromptRead(r) ==
  /\ r \in Readers
  /\ promptReads < MaxCount
  /\ promptReads' = promptReads + 1
  /\ promptCounts' = promptCounts + AdviceCounts(r)
  /\ UNCHANGED <<mode, lastKeys, lastMode, lastCmd, counts, keyCounts,
                 issued, counted, issuedIn, recordKeys>>

Next ==
  \/ \E c \in Commands, k \in Keys: Run(c, k)
  \/ \E m \in Modes: Switch(m)
  \/ \E r \in Readers: PromptRead(r)

Spec == Init /\ [][Next]_vars

\* Exactly one command is outstanding: the one whose hook has not fired yet.
EveryCommandCountedOnce ==
  issued - counted = IF lastCmd = Nil THEN 0 ELSE 1

\* Every count belongs to the mode the command really ran in.
CountsAttributedCorrectly == counts = issuedIn

RECURSIVE SumOver(_, _)
SumOver(f, S) ==
  IF S = {} THEN 0
  ELSE LET x == CHOOSE y \in S: TRUE IN
       f[x] + SumOver(f, S \ {x})

KeySumFor(m) ==
  SumOver([c \in Commands |-> SumOver(keyCounts[m][c], Keys)], Commands)

SumKeyCounts ==
  SumOver([m \in Modes |-> KeySumFor(m)], Modes)

\* When keys are recorded, every counted command contributes exactly one
\* key entry.
KeyCountsMatch ==
  SumKeyCounts = counted

\* One prompt read is one count.
PromptCountedOnce == promptCounts = promptReads

====
