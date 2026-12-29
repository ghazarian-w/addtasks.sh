# addtasks.sh

Scripts that add tasks and projects to [Amazing Marvin](https://amazingmarvin.com/)
through the Marvin CLI, tagging every item consistently from a single GTK window.

Everything is written for one person's workflow: the tag vocabulary, the project
names and the French prompts are personal. The code, though, is straightforward
to adapt — the vocabulary and the automation rules live in `tags.json`.

## What's here

| File             | Purpose                                                                  |
| ---------------- | ------------------------------------------------------------------------ |
| `Addtask.sh`     | Front end: where task names come from, and handing them to `marvin add`   |
| `TagDialog.py`   | The GTK window that tags a task (name, category/project, tags, extras)    |
| `tags.json`      | Vocabulary, labels and the per-category automation rules                  |
| `AddtaskSlam.sh` | Adds the two recurring Slam sessions (zone Slam + Lab')                    |
| `AddMangas.sh`   | Creates one project and N volume tasks per manga                          |
| `required.txt`   | External programs and libraries the scripts need                          |
| `LICENSE`        | CC0 1.0 Universal (public domain)                                         |

## Requirements

See `required.txt`. In short: `bash` 4+, the Marvin CLI (`marvin`), the Marvin
desktop app (`amazingmarvin`) with its local API server enabled, `python3` with
PyGObject and GTK 3 or 4, and one clipboard tool for `-s`. Ideal but optional:
`timer.sh` installed as `timer`, which is credited for every added task.

No internet connection is involved: the CLI talks to the desktop app's local API
server (default `http://localhost:12082`), which also works with cloud sync
disabled.

## Installation

Clone anywhere and put the directory on `PATH` (or symlink the scripts into
`~/bin`). `TagDialog.py` and `tags.json` are looked up next to `Addtask.sh`:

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
-l, --list            tag every line of the task list file
-L, --list-similar    tag once and reuse the tags for the whole list
-s, --selection       tag the current X/Wayland text selection
-p, --prompt          tag tasks one at a time until the window is closed
-u, --unique          tag a single task
-P, --project         create a single project
-h, --help            show this help
```

Running with no argument or with an unknown one prints the usage and exits with
status 2.

## The window

One window holds everything, so a task is tagged in one pass instead of eight
dialogs:

* **Task name** — typed in the same window for `-u`/`-p`/`-P` (prefilled for
  `-s`). For `-l`/`-L` it is shown as text: the current task, or the example that
  the whole list will be tagged with.
* **Catégories / Projets** — two separate lists, each with its own filter box.
  The project list is loaded from the desktop app the first time you open that
  tab (`marvin list --text --filter "type:project" --desktop`), so no backup file
  is involved. Type to filter; the first match is selected for you, so
  "type, Enter, Enter" tags and saves.
* **Appareil / Lieu / Partage / Réel / Priorité / Temps** — radio groups and one
  entry. Apart from the "En plus" extras, **everything is mandatory**: each group
  always holds a value (its default from `tags.json`, or its first entry) and the
  window will not save without a category and a time estimate.
* **En plus** — today, tomorrow, "dans N jours", a note, a reward and the
  `@SuperImportant` / `@Excluded` / `@Delayed` / `@Done` labels, as checkboxes
  and entries instead of a dialog that reopens for every extra.

### Rules, and overriding them

Choosing a category applies its rule from `tags.json`:

```
Onglets  →  AnyComputer · Anywhere · Unshareable · ~20 · *p3
```

The rule is written under the category list and every value it sets stays
editable. Touch a field and it becomes yours; the hint line then says
*(modifié à la main)*. `Ctrl+R` re-applies the category rule, discarding manual
overrides — so it only visibly changes something when the current category has a
rule and one of its values was edited (or came from another category). Picking a device also implies a place (`Pride`/`Despair` → `Maison`,
`Vanity`/`Greed` → `Anywhere`), unless the rule or you say otherwise.

### Keys

| Key | Action |
| --- | --- |
| `Enter` | save the task (and move on to the next one in `-p`/`-l`) |
| `Esc` | close the window and stop the run |
| `Ctrl+R` | re-apply the category rule |
| `Ctrl+1` / `Ctrl+2` | Catégories / Projets |

### Cancelling

**Closing the window ends the run**, even in the middle of a list: this is the
way to stop a batch. Tasks already confirmed are already added, the remaining
lines of the list file are left alone, so it can be re-run after deleting the
lines that went through.

### Exit status

`0` success; `1` when `marvin` or `python3` is missing, when the list file is
missing, or when at least one item could not be added; `2` bad usage. A closed
desktop app is reported but does not fail the run.

## Configuration

There is no configuration file beyond `tags.json`: the handful of settings sit in
the block at the top of the script that uses them and can be overridden from the
environment.

`Addtask.sh`:

| Variable               | Default                                        |
| ---------------------- | ---------------------------------------------- |
| `list_file`            | `~/Sync/Notes/Organisation/todo_list.md`        |
| `marvinServerUrl`      | empty — the host:port from `~/.config/marvin-cli.json`, else `localhost:12082` |
| `marvinAppCommand`     | `amazingmarvin`                                 |
| `marvinServerGrace`    | `3` — seconds to wait when the app is already open |
| `marvinStartupTimeout` | `30` — seconds to wait after launching the app  |
| `marvinAutoStart`      | `1` — set to `0` to only report a closed app    |
| `timerAddSeconds`      | `60` — seconds earned on the timer per added task; `0` turns it off |
| `timerAddCommand`      | `timer` — the command used for that credit      |

`TagDialog.py` reads `<script dir>/tags.json` (or `--config`): the category list,
the tag vocabularies, the labels, the `device → place` implications, the rules,
and `defaults` — the value each group starts on. Adding a category, a rule or a
default is one line there, and it is the only place those live.

`AddMangas.sh`: `client`, `createProjects` (set to `0` to stop re-adding the
project entries), `mangaTags`, and the `mangas` array.

`AddtaskSlam.sh`: `marvinServerUrl`, `marvinAppCommand`, `marvinServerGrace`,
`marvinStartupTimeout`, `marvinAutoStart`, `timerAddSeconds`, `timerAddCommand`.

## Earning time on the timer

timer.sh is the countdown of your entertainment allowance, and it only ever goes
up when you recharge it by hand. Adding tasks is work that earns that time, so
`Addtask.sh` and `AddtaskSlam.sh` recharge it once for every item `marvin add`
accepts:

```sh
timer add-seconds 60        # timerAddSeconds, per added task
```

One call per added item, in every mode (a `-P` project counts as one too), never
for something `marvin add` rejected. `timerAddSeconds` sets the amount;
`0` — or anything that is not a positive integer — turns the credit off, and
`timerAddCommand` names the command if yours is not on `PATH` as `timer`. The
credit is best-effort: a missing or failing timer prints a single line and the
run carries on, and the total is reported when the run ends
(`Timer credited: +120s.`). `AddMangas.sh` is left out — it adds Virginie's
tasks, not yours.

## Notes / design decisions

* **The app is the server.** Each script checks the desktop app's local API
  server instead of pinging the internet, at the same host and port the CLI uses
  (read from `~/.config/marvin-cli.json`, `localhost:12082` by default). The
  probe is a Python `socket.create_connection`, so a server bound to `::1` is
  found just as well as one bound to `127.0.0.1` — a `127.0.0.1`-only probe
  reports a running app as closed.
* **The check never blocks.** If the app is open but its API server is off, the
  script says so (and where to switch it on) and carries
  on: the CLI falls back to the public API, and `marvin add` is the real test.
  The app is only launched when its process is not running at all, so a closed
  *server* never restarts an open app.
* **The backup folder is out of the picture.** The project list comes from the
  app itself through `marvin list`, so there is no `jq`, no `xz`, no decompressed
  archive lying around, and no stale list.
* **`tags.json` is the single source of truth** for the vocabulary, the defaults
  and the rules.
* **`#category` is resolved by Marvin, not by us.** Names with spaces are quoted
  (`#"Album photo"`), which is the documented form; nothing is rewritten.
* **Nothing is written outside Marvin**: no counters, no cache, no lock file.
* **Once a date has passed, the Slam sessions move to the next month**, so a run
  late in the month does not schedule tasks in the past.
* Input is not validated: estimates, notes and day counts are typed by hand and
  passed through to `marvin` as-is.

## License

CC0 1.0 Universal — see `LICENSE`.
