# addtasks.sh

Scripts that add tasks and projects to [Amazing Marvin](https://amazingmarvin.com/)
through the Marvin CLI, using a few `zenity` dialogs to tag every item
consistently.

Everything is written for one person's workflow: the tag vocabulary, the
project names and the French prompts are personal. The code, though, is
straightforward to adapt.

## What's here

| File              | Purpose                                                                   |
| ----------------- | ------------------------------------------------------------------------- |
| `Addtask.sh`      | Interactive tag wizard; can also consume a list file or the text selection |
| `AddtaskSlam.sh`  | Adds the two recurring Slam sessions (zone Slam + Lab')                    |
| `AddMangas.sh`    | Creates one project and N volume tasks per manga                          |
| `SharedFunctions` | Sourced configuration and helpers shared by the scripts above             |
| `LICENSE`         | CC0 1.0 Universal (public domain)                                         |

## Requirements

* `bash` 4+
* [Marvin CLI](https://github.com/amazingmarvin/marvin-cli) (`marvin`) on `PATH`
* `zenity` (GTK dialogs)
* `jq` and `xz` — only needed when picking a project, to read the latest Marvin
  backup
* a clipboard tool for `-s`: `xsel`, `wl-clipboard` or `xclip`
* `curl` or `ping` for the connectivity check

Optional, for the timer integration in `SharedFunctions`: `timer.sh`, and
`whatbindkeyisused.sh` for `get_keybind`. Both are queried lazily, so a missing
one no longer breaks a shell that sources the file.

## Installation

Clone anywhere and put the directory on `PATH` (or symlink the scripts into
`~/bin`):

```sh
ln -s "$PWD/Addtask.sh"     ~/bin/addtask
ln -s "$PWD/AddtaskSlam.sh" ~/bin/addtask-slam
ln -s "$PWD/AddMangas.sh"   ~/bin/addmangas
```

The scripts locate `SharedFunctions` next to themselves
(`$(dirname "${BASH_SOURCE[0]}")`), so symlinked or sourced copies work and the
repository is the only place the code lives.

## Usage

```sh
addtask -h
```

```
-l, --list            add every line of the task list file
-L, --list-similar    same, but tag once and reuse the tags for the whole list
-s, --selection       add the current X/Wayland text selection
-p, --prompt          add tasks one at a time until the prompt is cancelled
-u, --unique          add a single task
-P, --project         add a single project
-h, --help            show this help
```

Running with no argument or with an unknown one prints the usage and exits with
status 2.

### The dialogs

The wizard asks, in order, for: category, device, location, sharing, whether the
thing *really* has to be done (`Actual`/`Fancy`), a time estimate, a priority,
and then any number of extras (reward, `+today`, `+tomorrow`, `+Nd`, a note,
`@SuperImportant`, `@Excluded`, `@Delayed`, `@Done`).

Some answers imply others: `Pride`/`Despair` mean `@Maison`, `Vanity`/`Greed`
mean `@Anywhere`, and several categories preset the whole tag set — see
`categoryRules` in `Addtask.sh` (`Organisation`, `Onglets`, `Scripting`,
`Recherches`, `Articles`, `Slam`, `Boulot`, `Administration`, `Bricolage`,
`Menage`, `Graphisme`). The table is the only place those rules live now; adding
one is a single line.

A generated task looks like:

```
Payer la facture #Administration @Untouched @AnyComputer @Anywhere @Shareable @Actual ~15 *p1
```

* `#Category` — category or project (spaces become `_`)
* `@Appareil`, `@Lieu`, `@Partage` — device, place, shareability
* `@Actual` / `@Fancy` — is it really something that must be done
* `~minutes` — time estimate; `*p1`/`*p2`/`*p3` — priority
* `+date`, `--note`, `$reward`, extra `@tags` — the extras

### Cancelling

**Closing any dialog ends the run**, even in the middle of a list: this is the
way to stop a batch. Tasks already added stay added; the rest of the list file
is left alone, so it can be re-run after deleting the lines that went through.

### Exit status

`0` success, `1` when `marvin`, `jq`/`xz`, the backup folder or the list file is
missing, or when at least one item could not be added, `2` bad usage.

## Configuration

All settings live in `SharedFunctions` and every one of them can be overridden
from the environment or from the calling session, because they are assigned
with `: "${name:=default}"`:

| Variable              | Default                                          |
| --------------------- | ------------------------------------------------ |
| `list_file`           | `~/Sync/Notes/Organisation/todo_list.md`          |
| `archiveMarvinFolder` | `~/Documents/AmazingMarvinBackups`                |
| `RFo`, `SFo`          | `${XDG_STATE_HOME:-~/.local/state}/addtasks`      |
| `countFile`           | `$RFo/count`                                      |
| `tempCount`           | `$RFo/tempcount`                                  |
| `timerLog`            | `$RFo/timers.log`                                 |
| `reserveCount`        | `$SFo/reservecount`                               |
| `connectivityUrl`     | `https://duckduckgo.com/`                         |
| `freq`                | `5` (timer tick, seconds)                         |
| `zenitySmall` … `zenityFS` | dialog geometry, mirroring the `*_opts` arrays |

`RFo`/`SFo` are the runtime/sync folders, normally exported by the user's
session. With no session defining them the scripts fall back to the state
directory above instead of the old `/count` and `/reservecount` paths.

`SharedFunctions` is safe to source more than once, exports nothing (so nothing
leaks into `marvin` or other child processes), and reads the timer counters on
demand through `time_count`, `time_temp`, `time_reserve` and
`time_reserve_hours` rather than caching them.

## Notes / design decisions

* **The Marvin backup is read-only.** The project list is streamed from the
  newest `AmazingMarvinBackup_*.json.lzma` straight into `jq`
  (`xz -dc … | jq …`); nothing is decompressed into the backup folder and
  nothing is deleted from it. It is also only read when a project is actually
  picked, so the common paths stay fast.
* **Once a date has passed, the Slam sessions move to the next month**, so a run
  late in the month no longer schedules tasks in the past.
* **The timer is only credited for tasks Marvin actually accepted** (`marvin add`
  exit status), and `+1` is computed from the file on disk, not from a value
  cached at startup.
* **The connectivity check returns an exit status** (`check_internet || exit 1`).
  It still sets `connected` for old callers, but testing `if $connected` was
  silently true when the variable was empty.
* Input is not validated: the estimates, notes and day counts are typed by hand
  and passed through to `marvin` as-is.

## License

CC0 1.0 Universal — see `LICENSE`.
