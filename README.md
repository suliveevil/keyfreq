# Keyfreq fork

## About

This is a fork of [`keyfreq`](https://github.com/dacap/keyfreq), which counts how
often you run each Emacs command.  The fork keeps the statistics file small and
diffable, and rebuilds the HTML report around an interactive keyboard heat map.

Compared with upstream:

| | upstream | this fork |
| --- | --- | --- |
| saving | regenerates the whole file on every save | appends one journal line; the snapshot is rebuilt only at compaction |
| statistics file | churns on every save | one appended line per save, nothing rewritten |
| report | one table per mode, stacked | one table at a time, chosen from a menu |
| heat map | one static canvas per mode | a single interactive canvas |
| shortcuts | resolved in the global keymap | resolved in each mode's own keymap |
| keys | resolved after the fact | recorded at press time, in a side file |
| time | cumulative only | today / 7 days / 30 days / one period per year, from the archives |

![The report](./assets/keyfreq-html-v2.png)

## The report

`M-x keyfreq-html-v2` writes a **single self-contained HTML file** -- the
stylesheet and the script are inlined, so the report can be moved, mailed or
committed and still works.  It opens the file in your browser; with a prefix
argument (`C-u`) it asks where to save instead of using a temporary file.

### Keyboard heat map

One canvas and a row of menus, with nothing else on the page:

* **Mode** -- `All major modes` or any single mode.  It drives the heat map
  *and* the table below it, so choosing `org-mode` shows org-mode's keys and
  org-mode's commands together.
* **Scale** -- `sqrt` (default), `linear` or `log`.  Command usage spans four
  orders of magnitude; a linear scale leaves almost every key blank.
* **Period** -- the menu runs from the widest window to the narrowest and then
  back into history: `All time` (the default), `Today`, `Last 7 days`, `Last 30
  days`, this year, and the older years newest first.  Each holds its own
  range, so the years add up to `All time`.  Months are part of the year they
  fall in and are never offered on their own.
* **Hover** -- shows the key, the number of presses and its share.
* **Key caps** -- drawn the way a MacBook Air prints them: the shifted symbol
  above the base one (`:` over `;`, `!` over `1`), letters in upper case, and
  the Apple glyphs `⌃` `⌥` `⌘` `⇧` `⇥` `⇪` `⌫` `↩` for Control, Option,
  Command, Shift, Tab, Caps Lock, Delete and Return.  Both legends of a cap are the same physical
  key, so their presses are added together and either one can be hovered or
  clicked.
* **Click** -- focuses a key: it is outlined, the keys it is used with (a
  modifier with the keys it modifies, and the keys of a multi-key sequence)
  keep their heat, every other key fades to a flat grey so the map keeps its
  shape, and the table keeps only the commands that use it.  The status line
  switches to that key -- its presses, its share of the selection and how many
  commands use it.  Click the chip, press `Escape` or click the key again to
  clear it.
* **Modifiers** -- `C-`, `M-`, `S-`, `s-` and `A-` light the Control, Option,
  Shift and Command keys; `s-` is Super (Command), not the letter `s`, and
  names like `<return>` or `<space>` are matched to their key caps.
* **Exclude** -- a collapsible list of every command in the report, largest
  all-time count first, with a search box and a Clear all button.  Ticking a
  command drops its presses from the heat map, the table, the percentages and
  the counters above until the page is reloaded; the labels keep the all-time
  totals the table showed before anything was ticked.  The list is built by the
  page script from the tables the report already carries, so the file does not
  hold a second copy of the command list, and nothing is written back to
  Emacs: the checklist filters this report, not the log.

Heat is a single accent ramp over a neutral key cap rather than a rainbow: a
rainbow invents banding that is not in the data.  The canvas follows
`prefers-color-scheme` and scales with `devicePixelRatio`.

### The table

Below the map there is exactly one table -- the selected mode -- with
`Times`, `%`, `Command` and `Shortcut` columns.  Every column header sorts, and
clicking it again reverses the order.  Commands with no key binding sort last.

Only the selected table is rendered: the other modes stay in the document (so
the report still reads without JavaScript) but are hidden, and they are rebuilt
lazily when you pick them.

### Beyond the keyboard

A second card draws what the keyboard map cannot: the characters actually typed
(one node per non-ASCII character) and the commands with no key binding, grouped
by major mode as three rings -- modes inside, commands in the middle, the
characters those commands typed outside.  Drag a node, scroll to zoom, hover for
the count.

The card follows the `Period` menu too.  Its island holds the all-time picture;
choosing `Last 7 days` cuts that island down with the period's own presses and
recorded keys, so the rings show only the characters typed and the unbound
commands run in those seven days, not the all-time totals.  A period in which
nothing was typed outside the keyboard says so instead of drawing an empty
graph.

### Typed characters

Below the per-mode tables sits one more table: every character a self-insert
command produced, one row per distinct character, summed over all major modes.
It answers "which characters do I really type" rather than "which command ran";
`self-insert-command` spends its whole life typing whatever key started it, so
the per-mode tables can only show it as a single command.

Only single-character keys count.  Named keys (`RET`, `C-n`, `TAB`) stay in the
Shortcut column of the command tables, and the space bar -- recorded as `SPC` --
is printed as `␣` so it does not look like an abbreviation.  Remapped
self-insert commands (`org-self-insert-command` and friends) are included:
keyfreq treats any command whose name ends in `-self-insert-command` as a
character producer.

The rows are written most typed first, and the table follows the `Period` menu
and the `Exclude` list like every other view.  Click `Character` to sort
A-to-Z and click it again to reverse; `Times` and `%` toggle the same way.  That
order is local to this table: sorting characters does not reshuffle the per-mode
tables, whose `Shortcut` column does not exist here.

### Shortcuts are resolved per mode

Upstream resolved every shortcut against the currently active keymaps, in
practice `global-map`, so any command bound only in a major mode's keymap showed
no key at all.

The report now resolves each mode/command pair in that mode's own
`<mode>-map`, and:

* drops `menu-bar` / `tool-bar` / `tab-bar` / `mode-line` / mouse pseudo
  bindings -- they are not keystrokes;
* credits only the **first** real binding of a command.  `keyfreq` counts
  commands, so counting a press once per binding would multiply it;
* skips unprintable key ranges, so the file is always valid UTF-8.

Resolving is still a guess, though: a command with two bindings gets one of
them, and every typed character is the single command
`self-insert-command`, so on its own it cannot split the character area.
Recording the key at press time -- the next section -- fixes both.

### Recorded keys

With `keyfreq-record-keys` (the default) keyfreq also stores the key
sequence that actually invoked each command, taken from
`this-command-keys` at the moment it runs, in a side file
(`<keyfreq-file>.keys`):

``` elisp
(((org-mode . self-insert-command) . 100)     ; the counter, as always
((org-mode self-insert-command "a") . 60)     ; the side file
((org-mode self-insert-command "b") . 40)
((org-mode next-line "C-n") . 10)
((org-mode next-line "<down>") . 5)
```

The report draws the recorded keys when it has them and falls back to
resolving the command for older counts, so both are visible at once and
nothing has to be migrated.  Two things that were impossible become plain
facts: typed characters get their own keys, and a command bound twice
contributes to each binding by its real share.  The side file is materialised
by compaction, one line per (mode, command, key) used, so it never has to be
patched per keystroke.

Recorded shortcuts embedded in the HTML report use JSON pairs, so key names
containing punctuation remain unambiguous.  Reports generated by older
versions with pipe-delimited shortcut metadata are still readable.

The keys are archived **one file per day**, next to the counter archive of
the same day, so every period draws the keys that were really pressed during
it: `Last 7 days` is seven days of keys, not the all-time split scaled down.
A day archived before `keyfreq-record-keys` was turned on has no key file,
and that period falls back to the old behaviour -- the all-time proportions
applied to its counts:

``` elisp
((org-mode . next-line) . 10)          ; the counter, as always
((org-mode next-line "C-n") . 6)       ; the day's key archive
((org-mode next-line "<down>") . 4)
```

Only presses made after this version was installed have a key file, so a
fresh log is not comparable with an old one -- the old periods still borrow
the all-time split.

### Keys that never run a command

A command loop only sees commands, so some keys were invisible: the
answers to `y-or-n-p', the per-hit keys of `query-replace', and anything
else read with `read-event' / `read-char' / `read-key' while a command is
running.  `keyfreq-record-prompts' (the default) advises those three
functions and counts what they return:

* they are counted under the pseudo command `keyfreq-prompt', because no
  real command runs for them -- add that name to
  `keyfreq-excluded-commands' to hide the row again;
* they enter the same key file, so the heat map shows `y`, `n` and `q`
  for a replacement session.

What still cannot be recorded, at this level:

* `ESC` on its own.  Emacs maps it to `meta-prefix-char`, so it is a
  prefix, not a command: nothing runs and nothing is counted.  `ESC` followed
  by a key arrives as `M-<key>` (the heat map lights the Option key), and the
  ESC cap itself never lights up.
* other bare prefixes (`C-x`, `C-c`, `C-h`, ...), and any key that aborts
  instead of running a command;
* keys that go to a subprocess, as in `vterm` or `ansi-term`;
* keys pressed in other applications.

> The figures below are the author's own usage, not a property of the patch.
> On that log -- 5,028 mode/command pairs over 140 modes -- `org-mode` resolved
> **57.7%** of its presses to a key with the upstream code and **88.1%** with
> the fork.  `org-return` alone carried 57,708 presses there and displayed no
> key, although it is `RET`.  Your own split will differ; only the mechanism
> is general.

## Data flow

A keypress travels through five stages before it becomes a colour on a key cap.
The diagrams below walk the same pipeline at decreasing zoom: the whole trip,
the capture stage, the write path, and the read path.

### The whole trip

```mermaid
flowchart TD
    C1["1. Capture<br/>pre-command-hook + read-key advice"]
    C2["2. Buffer<br/>in-memory deltas: (major-mode . command) -> count"]
    C3["3. Trigger<br/>600s timer, Emacs quitting, or keyfreq-save-now"]
    C4["4. Persist<br/>append one log line; views and snapshot follow"]
    C5["5. Serve<br/>keyfreq-show, keyfreq-html-v2, keyfreq-json"]
    C1 -->|counting events| C2
    C2 -->|waiting for the disk| C3
    C3 -->|a save is due| C4
    C4 -->|log + views| C5
```

### Capturing: two entrances, two tables

The command loop only ever sees commands, never the keys a command reads while
it is running, so counting has two entrances. They also differ in *when* they
filter: command counters are filtered as they are recorded, key counters are
filtered at save time. That asymmetry is deliberate -- it is what keeps the two
files on the same terms.

```mermaid
flowchart LR
    H1["pre-command-hook<br/>commands inside the loop"] --> M["keyfreq-match-p<br/>excluded commands and regexps"]
    H2["advice on read-event, read-char, read-key<br/>keys read outside the loop"] --> M
    M --> T1["keyfreq-table<br/>(major-mode . command) -> count"]
    M --> T2["keyfreq-key-table<br/>(major-mode command key) -> count"]
```

One subtlety that is easy to misread: the pairing is one step out of phase. The
hook records the key belonging to the *previous* command -- `keyfreq--last-keys`
paired with `real-last-command` -- before it updates them, because the key is
known before a command runs while the command is only certain once it has run.

### Saving: one log, one snapshot, views rebuilt on demand

A save no longer rewrites the cumulative file. It appends one JSON line to
`<keyfreq-file>.log`, and the snapshot is only rewritten during compaction. That
is what keeps two Emacsen from queueing on a lock for every keystroke burst.

```mermaid
flowchart TD
    T["Save requested<br/>timer, Emacs quitting, or keyfreq-save-now"]
    F["Flush the fast counters, run daily upkeep<br/>no lock taken"]
    D["Compute three deltas<br/>counters, characters, keys"]
    A["Append one JSON line<br/>O_APPEND, create-lockfiles nil"]
    V["Write daily archive and .keys views<br/>failure leaves a leftover for next save"]
    C{"Log longer than keyfreq-log-compact-records?"}
    R["Compaction: rename log aside,<br/>write snapshot naming it, fold only the tail"]
    T --> F --> D --> A --> V --> C
    C -->|yes| R
    C -->|no| V
    A -.->|"append failed: deltas stay in memory, save returns nil"| D
```

The log line is `{"v":…,"b":…,"s":…,"t":…,"d":[…],"k":[…]}`: version, boot id,
sequence, epoch, counter deltas and key deltas. A missing or half-written line
is skipped and reported, never merged twice.

The snapshot still uses the old readable sexp format, with one header line:

``` elisp
;; keyfreq-absorbed: .emacs.keyfreq.log.compacting-20261206093000
((emacs-lisp-mode . forward-sexp) . 42)
```

Reading is `snapshot + live log + any aside the snapshot does not name`. An aside
that *is* named was already folded in, so it is deleted without replaying it.
That single rule is what prevents double counting after a crash between "write
snapshot" and "delete aside".

Compaction is the only operation that takes the lock: rename the live log to
`<log>.compacting-<stamp>`, read the aside until its size stops changing, write
the snapshot, wait two 10 ms rounds to catch writers still holding the old inode,
fold in only the *new* tail, then delete the aside. A lock held by another Emacs
skips compaction and nothing else -- saves keep appending.

If Emacs dies at the worst moment, the last autosave window (at most one
`keyfreq-autosave-timeout`, 600 s by default, and typically the 2 s the fast
counters hold) is what can be lost; the log itself is never truncated by a
writer.

### Why `.log` and `.keys` are two files

The two names are not two halves of one record that failed to be one file.
`.log` holds what a save produces; `.keys` holds something a counter cannot
express.

A counter is keyed by `(MODE . COMMAND)`. That pair cannot say which of two
bindings was pressed, and every typed character arrives as the single command
`self-insert-command`, so it cannot say which character was typed.
`this-command-keys`, read at press time, can -- but that adds a third field
and a far larger key space: one entry per (mode, command, key) instead of one
per (mode, command). Putting it in the counter file would break the sexp shape
older versions read, and bloat the file the All time view parses on every read.

The shapes stay separate, and so do the roles:

| file | entry | written | role |
| --- | --- | --- | --- |
| `<keyfreq-file>.log` | `(MODE . COMMAND)`, `(MODE COMMAND KEYS)` | every save, append | journal: the authoritative deltas, counters and keys in one JSON line |
| `<keyfreq-file>` | `(MODE . COMMAND)` | compaction | snapshot: the all-time counter total |
| `<keyfreq-file>.keys` | `(MODE COMMAND KEYS)` | compaction | the all-time key total |
| `<keyfreq-file>.chars` | `(MODE . COMMAND)` | compaction | inserted characters per command |

A save touches only the journal: one JSON line, `O_APPEND`, no lock. The three
views are rebuilt when the journal is compacted, and each holds only what has
been folded in so far -- presses made since then live in the in-memory tables
and in the journal.

That single line carries the counter delta and the key delta together (`"d"`
and `"k"`), so the two halves cannot disagree. That is exactly what the old
three-file scheme could not promise: three peer files had to reach the disk
together and Emacs cannot commit three files atomically. Now they are derived,
so a `.keys` that fails to be written, or that is deleted, is a view to rebuild
rather than a hole in the history.

```mermaid
sequenceDiagram
    participant Loop as command loop
    participant Mem as in-memory tables
    participant Save as keyfreq-table-save
    participant Log as keyfreq-file.log
    participant Snap as keyfreq-file + .keys + .chars
    participant Day as keyfreq-days/DATE.log + .keys
    Loop->>Mem: (mode . command), and (mode command key)
    Note over Save: timer, kill-emacs, or M-x keyfreq-save-now
    Save->>Mem: flush the fast counters, take the three deltas
    Save->>Log: append one JSON line {"d":[...],"k":[...]}
    Save->>Day: merge the same deltas into today
    Note over Save: append failed: deltas stay in memory, save returns nil
    opt log longer than keyfreq-log-compact-records
        Save->>Log: rename to .compacting-TIMESTAMP
        Save->>Snap: write the snapshot, header naming the aside
        Save->>Log: fold the new tail, delete the aside
    end
```

The daily directory repeats the split at day resolution: `2026-10-18.log`
beside `2026-10-18.keys`, so `Last 7 days` draws the keys really pressed in
those days instead of scaling the all-time split down. Two consequences worth
knowing when you look at the directory: `.log` can be momentarily absent right
after compaction -- the next append recreates it -- while the `.keys` views
stay; and `keyfreq-record-keys` nil leaves the key side empty without
disturbing the counters.

### Reading: three notions of time

```mermaid
flowchart LR
    P1["Time windows<br/>today, last 7 days, last 30 days<br/>summed from the daily archives"]
    P2["All time<br/>read from keyfreq-file"]
    P3["Monthly snapshots<br/>one per month, cumulative from the daily archives"]
    S["report-snapshots<br/>one table per period, each its own range"]
    J["Flattened row payload<br/>period, mode, command, count"]
    O["One self-contained HTML file<br/>heat map plus one table per mode"]
    P1 --> S
    P2 --> S
    P3 --> S
    S --> J --> O
```

Every snapshot holds the counts of **its own range**, not a running total: 2023
is what 2023 added, not the picture as it stood at the end of 2023.  The
periods are therefore disjoint and add up to `All time`, which is the point of
layering the archives the way the previous section describes.

A year is one period whether its data lives in a year archive or in the months
and days that fall in it, and a month is never offered separately, so nothing
can be counted twice.  Nothing outside the keyfreq data files is read -- in
particular the report never asks git for anything.

Shortcuts are attributed in this order, cheapest and most truthful first:

```mermaid
flowchart LR
    K1["Recorded keys<br/>keyfreq-file.keys"] -->|miss| K2["The mode's own keymap"] -->|miss| K3["global-map<br/>as a last resort"]
```

## Saving behaviour

See [Data flow](#data-flow) for a one-screen view of this section.

`keyfreq` keeps its statistics in `keyfreq-file` (by default `~/.emacs.keyfreq`),
one `((major-mode . command) . count)` entry per line.

Saving used to regenerate the whole file from the in-memory hash table, and the
writer emitted entries in reverse order, so every save rewrote every line: a log
of N entries produced a diff of roughly N lines touched, whatever you did in
between.

A save now appends one JSON line to `<keyfreq-file>.log` and commits nothing
else; the cumulative file is rewritten only when the journal is compacted (see
[Data flow](#data-flow)).  The file that is still patched in place is the day
archive, so its diff stays just the counters that moved:

* an entry that already exists keeps its line and only its counter is rewritten;
* a command that is not in the archive yet is appended as a new line, right
  before the closing parenthesis;
* every other byte is untouched, so `git diff` shows only what really changed.

The writer is also safer: it writes through a temporary file and renames it into
place, it never drops the in-memory deltas unless the data reached the disk, and
a truncated or damaged file is copied to `keyfreq-file.corrupt-<timestamp>`
before the readable entries are salvaged, instead of wiping the history.  The
same applies to the recorded-keys side file.

`M-x keyfreq-reset` clears everything the statistics consist of: the rollup,
the recorded keys and the whole daily-archive directory, plus both in-memory
tables.  It deletes nothing when another Emacs holds the lock.

One caveat on the lock: it is a local PID file, and it now guards only
compaction.  It keeps two Emacsen on the *same machine* from compacting at the
same time; a home directory shared over the network with another machine is not
covered, since a lock held there looks stale locally and is removed.  Saving
never waits for it, so quitting Emacs cannot hang on a lock.

### One file per day

Cumulative counters can only answer "since the beginning", so the fork also
writes one small file per day:

```
<keyfreq-file>                     cumulative rollup
<keyfreq-file>.log                 the append-only journal, not yet compacted
<keyfreq-file>.keys                the recorded keys (see above)
<keyfreq-file>.chars               inserted characters per command
<keyfreq-days>/.baseline.log       the rollup before the split
<keyfreq-days>/2026-10-18.log      today's deltas
<keyfreq-days>/2026-10-18.keys     today's recorded keys
<keyfreq-days>/2026-10-17.log      yesterday, frozen
<keyfreq-days>/2026-10-17.keys     yesterday's keys, frozen
<keyfreq-days>/2026-09.log         September, once compacted
<keyfreq-days>/2026-09.keys        September's keys, once compacted
<keyfreq-days>/2023.log            2023, once compacted further
<keyfreq-days>/2023.keys           2023's keys, once compacted further
```

The counter and the key archive of a day are written by the same save, so a
period always reads two files that agree with each other.

`<keyfreq-days>` is a `keyfreq-days` directory next to `keyfreq-file` unless
`keyfreq-daily-directory` says otherwise.

The daily archives are authoritative; `keyfreq-file` is a materialised view that
`M-x keyfreq-rebuild-rollup` can regenerate from the baseline plus every daily
file.  A failed archive write keeps the counters for the next save; a failed
rollup write still clears them (they are safely archived) and rebuilds the
rollup on the next save.

Cost of reading a window, measured on a log with about 5,000 entries (it grows
with the number of entries, not with this particular history):

| window | files | parse |
| --- | --- | --- |
| today | 1 | 0.6 ms |
| last 7 days | 7 | 13 ms |
| last 30 days | 30 | 16 ms |
| all time | 1 (`keyfreq-file`) | 14 ms |

Each save touches only `<keyfreq-file>.log` and today's file, so the archives stay
friendly to version control.

### Compaction

One file per day means the directory only ever grows.  Two thresholds thin it
out, coarse at the old end and fine at the recent one:

```
last 30 days           one file per day    2026-10-18.log
older, up to a year    one file per month  2026-09.log
older still            one file per year   2023.log
```

Set `keyfreq-daily-retention` and the days older than it are folded into one
file per month; set `keyfreq-monthly-retention` and the months older than it
are folded into one file per year.  Either happens once a day, while saving;
`M-x keyfreq-compact-archives` does both on demand, and a prefix argument
overrides the number of days.

A coarser archive carries exactly the counts of the finer ones it replaces, so
no period loses anything: `Last 30 days` still reads day files, a year still
reads the months and days that fall in it, and `M-x keyfreq-rebuild-rollup`
reads all three.  What changes is the resolution of the older end of the
history, and the number of files in the directory.

`keyfreq-daily-retention` has to be at least 30: below that, the `Last 30 days`
view would lose the day files it reads.

Compaction is safe to interrupt: the files are moved to a staging directory
before they are added up, and the coarser archive is written from that staging
area alone, so finishing an interrupted run produces the same numbers rather
than twice the counts.

## Drawbacks

1. The keyboard layout is **hardcoded** (Apple).  Feeding it a JSON layout from
   [keyboard-layout-editor.com](http://www.keyboard-layout-editor.com/) would
   generalise it.
2. Counters collected before `keyfreq-record-keys` was enabled are still a map
   of **hotkeys**, not of typing: the key is resolved afterwards, a command with
   two bindings is drawn on its first one, and typed characters collapse into
   the single `self-insert-command` counter.  The recorded keys fill that gap
   only for presses made after the setting was turned on, so a fresh log is not
   comparable with an old one.
3. Those old counters are what the numbers below describe.  On the author's log
   roughly 49% of the recorded presses are mouse events, 22% are typing
   collapsed into `self-insert-command`, 10% resolve to no binding at all, and
   only about 29% land on a physical key.  Recording the keys moves the typing
   share onto real key caps, but the mouse share stays: those proportions depend
   entirely on how you use Emacs, so treat them as an illustration, not as a
   normalisation.
4. Auto-generated key descriptions can be surprising: in `dired`,
   `revert-buffer` is `<menu-bar> <file> <revert-buffer>` when you actually press
   `g`.  Pseudo bindings are now filtered out, so the row simply shows no key.
5. The month and year periods reach only as far back as the archives do: months
   before `keyfreq-daily-archive' was turned on are simply absent, and the
   baseline, which predates every archive, is counted into the earliest period
   there is.  The old git-history periods reached further back but needed the
   log to be committed.
6. `keyfreq-html` is now the same report as `keyfreq-html-v2` (kept for
   compatibility); there is no longer a separate plain-table page.
7. JavaScript is required for the heat map and for the single-table view.  With
   it disabled the report still lists every table, just as one long page.

## Installation

### Manually

Download this repository to a folder and add this folder to your `load-path`.

``` elisp
(require 'keyfreq)
(keyfreq-mode 1)
(keyfreq-autosave-mode 1)
```

An additional setting is required with this fork: the location of the keyfreq
folder, which holds the inlined `style.css` and `script.js`:

``` elisp
(setq keyfreq-folder "<keyfreq-installation-folder>")
```

### With use-package and quelpa

``` elisp
(use-package keyfreq
  :quelpa ((keyfreq :fetcher github :repo "KirmTwinty/keyfreq") :upgrade t :ensure t)
  :bind (("C-c k" . keyfreq-html-v2))
  :config
  (setq keyfreq-folder "~/.emacs.d/quelpa/build/keyfreq/")
  (keyfreq-mode 1)
  (keyfreq-autosave-mode 1)
  (setq keyfreq-excluded-commands
        '(self-insert-command
          mwheel-scroll))
  ;; To exclude commands:
  ;; (setq keyfreq-excluded-commands
  ;;     '(self-insert-command
  ;;       forward-char
  ;;       backward-char
  ;;       previous-line
  ;;       next-line))
  )
```

## How to use

| Command | What it does |
| --- | --- |
| `keyfreq-show` | How many times each command ran, in a buffer. |
| `keyfreq-html-v2` | The interactive report.  `C-u` asks where to save it. |
| `keyfreq-html` | Same report, kept for compatibility. |
| `keyfreq-json` | The raw statistics as JSON (`format: 2`). |
| `keyfreq-sort-file` | One-off normalisation: sort the statistics file by key. |
| `keyfreq-rebuild-rollup` | Regenerate `keyfreq-file` from the baseline, the daily archives and the month archives. |
| `keyfreq-compact-archives` | Fold days older than `keyfreq-daily-retention` into months, and months older than `keyfreq-monthly-retention` into years.  A prefix argument overrides the number of days. |
| `keyfreq-reset` | Delete all statistics: the data file, the recorded keys and the daily archives. |
| `keyfreq-save-now` | Save the counters immediately. |
| `keyfreq-where-is` | Keys a command is bound to; pass a keymap to see a mode's own bindings. |

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| `keyfreq-file` | `~/.emacs.keyfreq` | The snapshot; rewritten only during compaction. |
| `keyfreq-file-lock` | `<file>.lock` | Lock file for compaction only; saves never take it. |
| `keyfreq-log-file` | `<file>.log` | The append-only log; the authoritative copy of every counted press. |
| `keyfreq-log-compact-records` | `32` | Compact once the log exceeds this many lines. |
| `keyfreq-daily-archive` | `t` | Keep one file per day; `nil` writes no directory at all. |
| `keyfreq-daily-directory` | next to `keyfreq-file` | Where the daily archives live. |
| `keyfreq-daily-retention` | `nil` | Days of daily archives to keep; older ones are folded into a file per month.  `nil` keeps every day.  At least 30. |
| `keyfreq-monthly-retention` | `nil` | Months of monthly archives to keep; older ones are folded into a file per year.  `nil` keeps every month. |
| `keyfreq-html-history` | `t` | Offer one period per year, built from the archives.  Each holds its own range, so they add up to All time.  `nil` keeps only Today / 7 days / 30 days / All time. |
| `keyfreq-coding-system` | `nil` | Coding system of the file; `nil` detects it, so an existing file keeps its encoding. |
| `keyfreq-record-keys` | `t` | Record the key sequence that invoked each command, in `<keyfreq-file>.keys`. |
| `keyfreq-record-prompts` | `t` | Also count keys read outside the command loop (`y-or-n-p`, `query-replace`), under `keyfreq-prompt`.  Has a `:set` function, so `setopt` applies it at once. |
| `keyfreq-key-file` | `nil` | Where the recorded keys live; `nil` derives it from `keyfreq-file`. |
| `keyfreq-excluded-commands` | `nil` | Commands that are never counted (noise such as `mouse-*`). |
| `keyfreq-excluded-regexp` | `nil` | Regexps of commands that are never counted.  Compiled once per value; an entry that does not compile is reported once and ignored, and `setopt` refuses it. |
| `keyfreq-autosave-timeout` | `600` | Seconds between automatic saves. |

## Running the tests

All six suites are [ERT](https://www.gnu.org/software/emacs/manual/html_node/ert/)
suites, and all six need the runner on the command line -- loading a file no
longer runs its tests:

``` sh
./verify/run-checks.sh    # all six suites plus the Python model checker
```

| Suite | Tests | What it covers |
| --- | --- | --- |
| `test/keyfreq-tests.el` | 39 | Saving, logging, archives, compaction, recorded keys, the rollup. |
| `test/keyfreq-html-tests.el` | 19 | The HTML report: escaping, anchors, heat map, periods, sorting. |
| `test/keyfreq-ert-tests.el` | 22 | Regressions for what was broken and fixed in this fork. |
| `test/keyfreq-fast-tests.el` | 5 | The fast counter path and its flush. |
| `test/keyfreq-adversarial-tests.el` | 16 | Torn writes, failed archives, live locks, two Emacsen, PID reuse. |
| `test/keyfreq-property-tests.el` | 6 | Round-trip properties of load/save over generated inputs. |

`ert-run-tests-batch-and-exit` exits non-zero when something fails, so the
suites work in CI as they are.  A single test, or everything matching a
pattern, runs through a selector:

``` sh
emacs -Q --batch -l test/keyfreq-tests.el \
      --eval "(ert-run-tests-batch-and-exit 'keyfreq-persist-menu-order-starts-at-all-time)"
emacs -Q --batch -l test/keyfreq-tests.el \
      --eval '(ert-run-tests-batch-and-exit "compaction")'
```

Interactively, `M-x ert` runs them with the usual ERT buffer, and
`M-x ert-run-tests-recently-failed` re-runs only what just failed.

All six build their own fixtures in a temporary directory, never touch your
real `keyfreq-file`, and remove that directory when Emacs exits.  The tests do
not depend on each other: ERT runs them in an order of its own, and each one
also passes when run alone.

Two things differ from the hand-rolled suites these replaced.  A test stops at
its first failing assertion instead of running every assertion in the block and
printing a tally, which is what makes `M-x ert-run-tests-recently-failed`
useful.  And every suite byte-compiles without warnings, so a compiled copy
behaves exactly like the source:

``` sh
cd test && emacs -Q --batch -f batch-byte-compile keyfreq-tests.el \
                                keyfreq-html-tests.el \
                                keyfreq-ert-tests.el
```

That needs the `(defvar ...)` block at the top of each file: the suites rebind
keyfreq options with `let' and `setq', keyfreq.el is only loaded when the tests
run, and without those declarations the byte compiler would bind the options
lexically and every test that rebinds `keyfreq-file' would silently stop
working.

## Changes in this fork

What this fork adds on top of upstream 1.7, newest first.  The source file
carries no version notes of its own, so this list is where the differences
live.

### Data that used to be lost or counted twice

* **Compaction never deletes an archive it could not read.**  A truncated day
  file used to parse as an empty table, so compaction folded nothing into the
  month and then deleted the day: the counts were gone and nothing said so.
  The staged files are now read strictly, and a file that is not a keyfreq log
  aborts the whole run before anything is deleted -- the file stays in the
  staging directory with a `.corrupt-<timestamp>` copy beside it.
* **A key press is archived once, never twice.**  The delta that reached the
  journal is archived at most once: a failed archive write parks it for the next
  save instead of adding the same presses to the day a second time, and
  compaction subtracts from `keyfreq-key-table` exactly the records it folded
  into `<keyfreq-file>.keys`.
* **A session where every command is excluded still writes its keys.**  An
  empty counter table used to make `keyfreq-table-save` return early, which
  left the recorded keys growing in memory for the rest of the session.
* **`keyfreq-json` no longer drops entries.**  The old format flattened command
  indices and counts into one list and tested both with `member`, so an entry
  vanished whenever a count happened to equal an index or another count.  The
  export is now `{"format":2,"commands":[...],"frequencies":[[MODE,[[INDEX,
  COUNT],...]],...]}`, with commands and modes ordered by name, so the same data
  always produces the same bytes.  **Consumers of the old `format: 1` layout
  have to be updated.**

### Counting is attributed to the mode a command ran in

`keyfreq-pre-command-hook` runs *before* the command, so reading `major-mode`
there attributed a buffer-switching command to the buffer it was about to
leave: `find-file` showed up under the mode you were in when you pressed it.
The mode is now taken from `keyfreq--last-mode`, the buffer as it was when the
command started, and the recorded keys follow the same rule.

### Options that cannot break the mode

* `keyfreq-excluded-regexp` is compiled once per value into a cached filter,
  and a value that does not compile is reported once and then ignored -- a typo
  used to make `keyfreq-match-p` signal on **every** key press.  Setting it
  through Customize (`setopt`, `M-x customize`) refuses an invalid regexp
  outright; a plain `setq` is accepted and degrades to "exclude nothing".
* `keyfreq-record-prompts` has a `:set` function, so turning it off while
  `keyfreq-mode` is on removes the advice immediately instead of waiting for
  the next toggle.
* Turning `keyfreq-mode` off flushes what was counted, and the mode itself
  hooks `kill-emacs-hook`, so counting without `keyfreq-autosave-mode` no
  longer loses the session's counts on quit.

### The report and the text output

* The shortcut index is built in one pass over the entries instead of scanning
  the whole table once per major mode.
* The HTML table is inserted directly instead of building a string and
  inserting it, which halves the characters allocated for a large report.
* `keyfreq-format-list` prints a key that is not a symbol instead of signalling,
  and a period whose total is zero no longer divides by zero.
* The Today / 7 days / 30 days views read the day archives once and sum them,
  instead of reading the same files once per view.
* `keyfreq--mode-keymaps` is documented as the list form of
  `keyfreq--mode-keymap`; the report itself only needs the single keymap.

### Periods are disjoint, and the menu starts at All time

A period now holds what **that range added**, not a running total, so the
periods add up to `All time`: 2023 is what 2023 added, not the picture as it
stood at the end of 2023.  The menu runs `All time`, `Today`, `Last 7 days`,
`Last 30 days`, the current year, then the older years newest first.  A month is
part of its year and is never a period of its own.

### The archive directory is layered

Days for the last month, months for the current year, one file per year for
everything before:

```
<keyfreq-days>/2022.log            a year, once its months are folded in
<keyfreq-days>/2026-10.log         a month, once its days are folded in
<keyfreq-days>/2026-10-26.log      a day, still being written
```

`keyfreq-daily-retention` and `keyfreq-monthly-retention` fold the older end on
their own, once a day while saving, and `M-x keyfreq-compact-archives` does it
on demand.  A coarser archive carries exactly what the finer ones held, so
`Last 30 days`, the year periods and `keyfreq-rebuild-rollup` all read every
layer alike.  Compaction is safe to interrupt: the files are moved to a staging
directory before they are added up, so finishing an interrupted run yields the
same counts rather than twice the counts.

### The report reads nothing outside its own data files

The period menu no longer reads the git history of `keyfreq-file`.  Every period
is built from the archives above, so nothing outside the keyfreq data directory
is consulted, and the history reaches exactly as far back as the archives do.

### Recorded keys are archived one file per day

Keys are written next to the counter archives, `2026-10-26.keys` beside
`2026-10-26.log`, so a period draws the keys really pressed during it instead of
borrowing the all-time split.  A period whose keys were never archived falls back
to the old behaviour, and a key archive that fails to write keeps its deltas in
memory so no day of keys is silently dropped.

### Saving and robustness (earlier changes)

* Saving appends one line to `<keyfreq-file>.log`; the snapshot is rewritten
  only during compaction, so version control sees one changed file per
  compaction instead of a rewritten table on every save.
* Writes go through a temporary file and an atomic rename, and a failed write
  never corrupts the in-memory table.
* `keyfreq-sort-file` normalises the file on demand.
* Saving never waits for the lock: only compaction claims it, so quitting
  Emacs cannot hang on another Emacs.
* `keyfreq-reset` also deletes the recorded keys, the daily archives and the
  log, and no longer clears the tables when it cannot lock.  Turning `keyfreq-mode` off
  removes the prompt advice.
* A damaged keys file is backed up and rewritten instead of failing on every
  later save.
* `keyfreq-excluded-regexp` has its proper custom type, and a value that does
  not compile can no longer break every key press.
* The file is lexically bound, byte-compiles without warnings and uses spaces
  for indentation throughout.
