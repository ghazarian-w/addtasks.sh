# addtasks.sh

Scripts that add tasks and projects to [Amazing Marvin](https://amazingmarvin.com/)
through the Marvin CLI, using a few `zenity` dialogs to tag every item
consistently.

Everything is written for one person's workflow: the tag vocabulary, the
project names and the French prompts are personal. The code, though, is
straightforward to adapt. Each script is self-contained — no shared library to
install or keep in sync.

## What's here

| File             | Purpose                                                                    |
| ---------------- | -------------------------------------------------------------------------- |
| `Addtask.sh`     | Interactive tag wizard; can also consume a list file or the text selection  |
| `AddtaskSlam.sh` | Adds the two recurring Slam sessions (zone Slam + Lab')                     |
| `AddMangas.sh`   | Creates one project and N volume tasks per manga                           |
| `required.txt`   | External programs the scripts call                                          |
| `LICENSE`        | CC0 1.0 Universal (public domain)                                          |

## Requirements

See `required.txt`. In short: `bash` 4+, the Marvin CLI (`marvin`), the Marvin
desktop app (`amazingmarvin`), `zenity`, `jq` and `xz` (the last two only for
picking a project, to read the newest Marvin backup), plus one clipboard tool for
`-s`.

The scripts talk to the desktop app's **local API server**, so the app has to be
running with that server enabled (API settings in the app, default
`http://localhost:12082`). No internet connection is involved — this also works
with cloud sync disabled.

## Installation

Clone anywhere and put the directory on `PATH` (or symlink the scripts into
`~/bin`):

```sh
ln -s "$PWD/Addtask.sh"     ~/bin/addtask
ln -s "$PWD/AddtaskSlam.sh" ~/bin/addtask-slam
ln -s "$PWD/AddMangas.sh"   ~/bin/addmangas
```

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
`categoryRules` at the top of `Addtask.sh` (`Organisation`, `Onglets`,
`Scripting`, `Recherches`, `Articles`, `Slam`, `Boulot`, `Administration`,
`Bricolage`, `Menage`, `Graphisme`). The table is the only place those rules
live; adding one is a single line.

A generated task looks like:

```
Payer la facture #Administration @Untouched @AnyComputer @Anywhere @Shareable @Actual ~15 *p1
```

* `#Category` — category or project; a name with spaces is quoted (`#"Album photo"`), which is how Marvin resolves it
* `@Appareil`, `@Lieu`, `@Partage` — device, place, shareability
* `@Actual` / `@Fancy` — is it really something that must be done
* `~minutes` — time estimate; `*p1`/`*p2`/`*p3` — priority
* `+date`, `--note`, `$reward`, extra `@tags` — the extras

### Cancelling

**Closing any dialog ends the run**, even in the middle of a list: this is the
way to stop a batch. Tasks already added stay added; the rest of the list file
is left alone, so it can be re-run after deleting the lines that went through.

### Exit status

`0` success; `1` when the desktop app does not come up, when `marvin`, `jq`/`xz`,
the backup folder or the list file is missing, or when at least one item could
not be added; `2` bad usage.

## Configuration

There is no configuration file: the handful of settings sit in the configuration
block at the top of the script that uses them and can be overridden from the
environment.

`Addtask.sh`:

| Variable               | Default                                        |
| ---------------------- | ---------------------------------------------- |
| `list_file`            | `~/Sync/Notes/Organisation/todo_list.md`        |
| `archiveMarvinFolder`  | `~/Documents/AmazingMarvinBackups`              |
| `marvinServerUrl`      | `http://127.0.0.1:12082`                        |
| `marvinAppCommand`     | `amazingmarvin`                                 |
| `marvinStartupTimeout` | `30` — seconds to wait after launching the app  |
| `marvinAutoStart`      | `1` — set to `0` to only report a closed app    |

`AddMangas.sh`: `client`, `createProjects` (set to `0` to stop re-adding the
project entries), `mangaTags`, and the `mangas` array.

`AddtaskSlam.sh`: `marvinServerUrl`, `marvinAppCommand`, `marvinStartupTimeout`,
`marvinAutoStart`.

## Notes / design decisions

* **The Marvin backup is read-only.** The project list is streamed from the
  newest `AmazingMarvinBackup_*.json.lzma` straight into `jq`
  (`xz -dc … | jq …`); nothing is decompressed into the backup folder and
  nothing is deleted from it. It is also only read when a project is actually
  picked, so the common paths stay fast.
* **Once a date has passed, the Slam sessions move to the next month**, so a run
  late in the month no longer schedules tasks in the past.
* **No state outside Marvin.** The scripts read one backup and write nothing:
  no counters, no cache, no lock file, and no hook into the timer.
* **No connectivity check.** The CLI sends everything to the desktop app's local
  API server, so each script checks that port instead of pinging the internet
  (`marvin_server_up`, a plain `/dev/tcp` probe, ~40 ms when the app is open).
  When nothing answers, the app is launched with `amazingmarvin` and the script
  waits up to `marvinStartupTimeout` seconds for it (`ensure_marvin_running`).
  Marvin is normally open all day, so the launch path is the exception.
* Input is not validated: the estimates, notes and day counts are typed by hand
  and passed through to `marvin` as-is.

## License

CC0 1.0 Universal — see `LICENSE`.
