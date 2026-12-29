#!/usr/bin/env python3
"""TagDialog - one GTK window that tags Amazing Marvin tasks.

Replaces the chain of zenity dialogs: the task name, the category or project
picker, the tag groups and the extras all live in a single window, and the
per-category rules become *editable* defaults instead of forced values.

Output contract (stdout, one line per accepted task, flushed immediately so the
shell can hand each one to `marvin add` as it comes):

    <title>\\t<tags>        e.g. "Payer la facture\\t#Administration @Untouched ..."

Escape or closing the window stops the run; tasks already printed are kept.
Errors go to stderr with exit status 2.

GTK 4 is used when available and GTK 3 otherwise; both Gtk and Gdk versions are
pinned before import, because mixing namespaces is a hard error.
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

FIELDS = ("device", "place", "share", "obligation", "estimate", "priority")

# Order of the tag bits in the produced string, so the output stays stable.
TAG_ORDER = ("device", "place", "share", "obligation")


# --------------------------------------------------------------------------- #
# Pure logic (no GTK): config, rules, composition, filtering.
# --------------------------------------------------------------------------- #

def load_config(path):
    """Read tags.json, filling in the optional sections."""
    with open(path, encoding="utf-8") as handle:
        config = json.load(handle)
    for key in ("categories", "devices", "places", "shares", "obligations",
                "priorities", "labels"):
        config.setdefault(key, [])
    config.setdefault("rules", {})
    config.setdefault("device_places", {})
    return config


def quote_category(name):
    """Marvin resolves #category server-side; names with spaces are quoted."""
    if not name:
        return ""
    if " " in name:
        return '#"%s"' % name
    return "#" + name


def filter_items(items, query):
    """Case-insensitive substring filter, used by both pickers."""
    query = (query or "").strip().casefold()
    if not query:
        return list(items)
    return [item for item in items if query in item.casefold()]


def describe_rule(category, rule, manual=()):
    """Human-readable summary of the rule that fired, for the hint line."""
    if not rule:
        return ""
    order = (("device", "appareil"), ("place", "lieu"), ("share", "partage"),
             ("obligation", "réel"), ("estimate", "temps"),
             ("priority", "priorité"))
    bits = ["%s %s" % (label, rule[field])
            for field, label in order if rule.get(field)]
    text = "Règle « %s » : %s" % (category, " · ".join(bits))
    if set(manual) & set(rule):
        text += "   (modifié à la main)"
    return text


def fetch_projects(marvin="marvin", timeout=20):
    """Project titles from the desktop app through the CLI.

    `marvin list --text --filter "type:project" --desktop` asks the local API
    server, so no backup file, no jq and no xz. --desktop keeps the CLI from
    falling back to the public API behind our back. Returns (titles, error).
    """
    try:
        result = subprocess.run(
            [marvin, "list", "--text", "--filter", "type:project", "--desktop"],
            capture_output=True, text=True, timeout=timeout,
        )
    except FileNotFoundError:
        return [], "%s: command not found" % marvin
    except subprocess.TimeoutExpired:
        return [], "%s list: timed out" % marvin
    except Exception as error:                       # noqa: BLE001 - report only
        return [], str(error)

    if result.returncode != 0:
        return [], (result.stderr.strip() or
                    "%s list exited with %d" % (marvin, result.returncode))

    titles, seen = [], set()
    for line in result.stdout.splitlines():
        title = line.strip()
        if title and title not in seen:
            seen.add(title)
            titles.append(title)
    titles.sort(key=str.casefold)
    return titles, ""


class TagState:
    """Values, derived flags and extra options for one task.

    A field is 'derived' when a rule set it. Touching a field makes it 'manual'
    and it stops being overwritten until the rules are re-applied, which is what
    Ctrl+R does.
    """

    def __init__(self, config):
        self.config = config
        self.defaults = config.get("defaults", {})
        self.reset()

    def options_for(self, field):
        """The allowed values of a group, in display order."""
        if field == "device":
            return list(self.config["devices"])
        if field == "place":
            return list(self.config["places"])
        if field == "share":
            return list(self.config["shares"])
        if field == "obligation":
            return list(self.config["obligations"])
        if field == "priority":
            return [priority["tag"] for priority in self.config["priorities"]]
        return []

    def default_value(self, field):
        if field in self.defaults:
            return str(self.defaults[field])
        options = self.options_for(field)
        return options[0] if options else ""

    # -- state ------------------------------------------------------------- #

    def reset(self):
        self.category = ""
        self.rule = {}
        self.values = {field: self.default_value(field) for field in FIELDS}
        self.derived = set()      # set by a rule
        self.from_device = set()  # set by the device -> place implication
        self.manual = set()       # set by the user
        self.extras = {
            "today": False,
            "tomorrow": False,
            "days": "",
            "note": "",
            "labels": {label: False for label in self.config["labels"]},
            "reward": "",
        }

    def choose_category(self, name):
        """Select a category or project and apply its rule to untouched fields."""
        self.category = name
        self.rule = self.config["rules"].get(name, {})

        for field in FIELDS:
            if field in self.rule:
                self.values[field] = str(self.rule[field])
                self.derived.add(field)
                self.from_device.discard(field)
                self.manual.discard(field)
            elif field in self.derived:
                # Was set by the previous category's rule (or by the device);
                # fall back to the default so nothing lingers from it.
                self.values[field] = self.default_value(field)
                self.derived.discard(field)
                self.from_device.discard(field)

        self.apply_device_place()

    def apply_device_place(self):
        """Pride/Despair imply Maison, Vanity/Greed imply Anywhere.

        A place the user picked, or one the category rule states, always wins;
        only a place that came from the device itself is replaced or dropped.
        """
        if "place" in self.manual or "place" in self.rule:
            return
        place = self.config["device_places"].get(self.values["device"], "")
        if place:
            self.values["place"] = place
            self.derived.add("place")
            self.from_device.add("place")
        elif "place" in self.from_device:
            self.values["place"] = self.default_value("place")
            self.derived.discard("place")
            self.from_device.discard("place")

    def set_field(self, field, value):
        """Called by the UI when the user changes a value themselves."""
        self.values[field] = value
        self.manual.add(field)
        self.derived.discard(field)
        self.from_device.discard(field)
        if field == "device":
            self.apply_device_place()

    def reapply(self):
        """Ctrl+R: put the rule values back, discarding manual overrides."""
        if self.category:
            self.manual.clear()
            self.choose_category(self.category)

    # -- output ------------------------------------------------------------ #

    def compose(self):
        """The tag string appended to the task title."""
        parts = []
        if self.category:
            parts.append(quote_category(self.category))
        parts.append("@Untouched")

        for field in TAG_ORDER:
            value = (self.values.get(field) or "").strip()
            if value:
                parts.append("@" + value)

        estimate = (self.values.get("estimate") or "").strip()
        if estimate:
            parts.append("~" + estimate)

        priority = (self.values.get("priority") or "").strip()
        if priority:
            parts.append(priority)

        # Sharing "Depending" adds the label, as the shell version did.
        if self.values.get("share") == "Depending":
            parts.append("@Delayed")

        extras = self.extras
        if extras["today"]:
            parts.append("+today")
        if extras["tomorrow"]:
            parts.append("+tomorrow")
        if extras["days"].strip():
            parts.append("+" + extras["days"].strip() + "d")
        if extras["note"].strip():
            parts.append("--" + extras["note"].strip())
        for label in self.config["labels"]:
            if extras["labels"].get(label):
                parts.append("@" + label)
        if extras["reward"].strip():
            parts.append("$" + extras["reward"].strip())

        seen, unique = set(), []
        for part in parts:
            if part not in seen:
                seen.add(part)
                unique.append(part)
        return " ".join(unique)


def clean_title(title):
    return " ".join(str(title).split())


def read_items(path):
    """Task names from a list file, blank lines skipped."""
    with open(path, encoding="utf-8") as handle:
        return [clean_title(line) for line in handle if line.strip()]


# --------------------------------------------------------------------------- #
# GTK layer (GTK 4 if installed, GTK 3 otherwise).
# --------------------------------------------------------------------------- #

def load_gtk():
    import gi

    last_error = None
    for version in ("4.0", "3.0"):
        try:
            gi.require_version("Gtk", version)
            gi.require_version("Gdk", version)
            from gi.repository import Gdk, Gtk

            return Gtk, Gdk, version
        except Exception as error:                   # noqa: BLE001 - try next
            last_error = error
    raise RuntimeError(str(last_error))


def _add(container, child):
    """Add a child to any of the containers used here, in GTK 4 or GTK 3.

    The four cases are all real: Gtk.Box appends in GTK4 but packs in GTK3,
    and a Gtk.ListBoxRow is a Gtk.Bin in GTK3 (add) but takes set_child() in
    GTK4 — it has neither append() nor pack_start().
    """
    if hasattr(container, "append"):        # Gtk.Box, Gtk.ListBox (GTK 4)
        container.append(child)
    elif hasattr(container, "pack_start"):  # Gtk.Box (GTK 3)
        container.pack_start(child, False, False, 0)
    elif hasattr(container, "set_child"):   # Gtk.ListBoxRow, Gtk.Frame (GTK 4)
        container.set_child(child)
    else:                                   # Gtk.ListBox, Gtk.ListBoxRow (GTK 3)
        container.add(child)


def _set_child(widget, child):
    """Gtk.Window/Gtk.ScrolledWindow: set_child in GTK4, add in GTK3."""
    if hasattr(widget, "set_child"):
        widget.set_child(child)
    else:
        widget.add(child)


def _set_wrap(label):
    if hasattr(label, "set_wrap"):
        label.set_wrap(True)
    elif hasattr(label, "set_line_wrap"):
        label.set_line_wrap(True)


class TagDialog:
    def __init__(self, args, config, items, Gtk, Gdk, GLib):
        self.args = args
        self.config = config
        self.items = items
        self.index = 0
        self.Gtk, self.Gdk, self.GLib = Gtk, Gdk, GLib
        self.GTK4 = Gtk.get_major_version() >= 4
        self.state = TagState(config)
        self.loop = GLib.MainLoop()
        self.emitted = 0
        self.projects_loaded = False
        self._quitting = False
        self._updating = False          # programmatic widget changes
        self._building = False          # programmatic selection changes
        self._build()

    # -- construction ------------------------------------------------------ #

    def _build(self):
        Gtk = self.Gtk
        window = Gtk.Window(title="Marvin — nouvelle tâche")
        window.set_default_size(780, -1)
        try:
            window.set_keep_above(True)
        except Exception:                            # noqa: BLE001 - optional
            pass
        self.window = window

        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        for setter in ("set_margin_start", "set_margin_end",
                       "set_margin_top", "set_margin_bottom"):
            getattr(outer, setter)(12)

        self._build_header(outer)
        self._build_pickers(outer)

        self.rule_label = Gtk.Label(label="", xalign=0)
        _set_wrap(self.rule_label)
        _add(outer, self.rule_label)

        self._build_groups(outer)
        self._build_extras(outer)
        self._build_hint(outer)
        self._build_buttons(outer)

        _set_child(window, outer)
        self._install_keys()
        self._refresh()

    def _build_header(self, outer):
        Gtk = self.Gtk
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        _add(row, Gtk.Label(label=self.args.heading, xalign=0))
        self.counter = Gtk.Label(label="", xalign=1)
        _add(row, self.counter)
        _add(outer, row)

        self.name_entry = None
        self.name_label = None
        if self.args.mode in ("list", "similar"):
            # Already written task, or the example in "similar" mode.
            self.name_label = Gtk.Label(label="", xalign=0)
            self.name_label.set_selectable(True)
            _set_wrap(self.name_label)
            _add(outer, self.name_label)
        else:
            self.name_entry = Gtk.Entry()
            self.name_entry.set_placeholder_text("Nom de la tâche")
            if self.args.name:
                self.name_entry.set_text(self.args.name)
            _add(outer, self.name_entry)

    def _build_pickers(self, outer):
        Gtk = self.Gtk
        self.notebook = Gtk.Notebook()

        # categories: static list from tags.json
        self.category_list = self._make_list()
        self.category_search = self._make_search("Filtrer les catégories…")
        self._wire_search(self.category_search, self.category_list,
                          self.config["categories"])
        self._fill_list(self.category_list, self.config["categories"])
        page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        _add(page, self.category_search)
        _add(page, self._make_scroller(self.category_list))
        self.notebook.append_page(page, Gtk.Label(label="Catégories"))

        # projects: separate list, filled from the desktop app on first visit
        self.project_list = self._make_list()
        self.project_search = self._make_search("Filtrer les projets…")
        self.project_hint = Gtk.Label(label="", xalign=0)
        _set_wrap(self.project_hint)
        project_page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        _add(project_page, self.project_search)
        _add(project_page, self._make_scroller(self.project_list))
        _add(project_page, self.project_hint)
        self.notebook.append_page(project_page, Gtk.Label(label="Projets"))
        self.notebook.connect("switch-page", self._on_switch_page)

        _add(outer, self.notebook)

    def _make_list(self):
        Gtk = self.Gtk
        listbox = Gtk.ListBox()
        listbox.set_selection_mode(Gtk.SelectionMode.SINGLE)
        listbox.connect("row-selected", self._on_row_selected)
        return listbox

    def _make_scroller(self, child):
        Gtk = self.Gtk
        scroller = Gtk.ScrolledWindow()
        scroller.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
        scroller.set_min_content_height(170)
        scroller.set_vexpand(True)
        _set_child(scroller, child)
        return scroller

    def _make_search(self, placeholder):
        Gtk = self.Gtk
        entry = Gtk.SearchEntry()
        entry.set_placeholder_text(placeholder)
        entry.connect("activate", lambda _e: self.save())
        return entry

    def _wire_search(self, entry, listbox, items):
        entry.connect("search-changed", self._on_search_changed, listbox, items)

    def _rows(self, listbox):
        """ListBox rows, in order (get_next_sibling() is GTK4-only)."""
        rows, index = [], 0
        row = listbox.get_row_at_index(index)
        while row is not None:
            rows.append(row)
            index += 1
            row = listbox.get_row_at_index(index)
        return rows

    def _fill_list(self, listbox, items):
        """Rebuild a picker: one row per item."""
        Gtk = self.Gtk
        self._building = True
        try:
            for row in self._rows(listbox):
                listbox.remove(row)
            for name in items:
                row = Gtk.ListBoxRow()
                label = Gtk.Label(label=name, xalign=0)
                label.set_margin_top(4)
                label.set_margin_bottom(4)
                label.set_margin_start(6)
                label.set_margin_end(6)
                _add(row, label)
                _add(listbox, row)
        finally:
            self._building = False

    # -- picker events ----------------------------------------------------- #

    def _on_search_changed(self, entry, listbox, items):
        keep = set(filter_items(items, entry.get_text()))
        for row in self._rows(listbox):
            label = row.get_child()
            text = label.get_text() if label is not None else ""
            row.set_visible(text in keep)

        # Keep the current pick when it still matches, otherwise move to the
        # first match: that makes "type, Enter, Enter" work.
        current = listbox.get_selected_row()
        visible = [row for row in self._rows(listbox) if row.get_visible()]
        if visible and (current is None or not current.get_visible()):
            self._building = True
            try:
                listbox.select_row(visible[0])
            finally:
                self._building = False
            self._apply_row(visible[0])

    def _on_row_selected(self, _listbox, row):
        if self._building or row is None:
            return
        self._apply_row(row)

    def _apply_row(self, row):
        label = row.get_child()
        if label is None:
            return
        name = label.get_text()
        if name:
            self.state.choose_category(name)
            self._refresh()

    def _on_switch_page(self, _notebook, _page, page_num):
        if page_num == 1:
            self._load_projects()

    def _load_projects(self):
        if self.projects_loaded:
            return
        self.projects_loaded = True
        self.project_hint.set_text("Chargement des projets…")
        titles, error = fetch_projects(self.args.marvin)
        if error:
            self.project_hint.set_text("Projets indisponibles : %s" % error)
            return
        self.project_hint.set_text("%d projet(s) — tapez pour filtrer"
                                   % len(titles))
        self._fill_list(self.project_list, titles)
        self._wire_search(self.project_search, self.project_list, titles)

    # -- tag groups -------------------------------------------------------- #

    def _radio_group(self, container, field, options, label):
        """One labelled row of radio buttons; "" means "not set"."""
        Gtk = self.Gtk
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        name = Gtk.Label(label=label, xalign=0)
        name.set_width_chars(9)
        _add(row, name)

        buttons, leader = {}, None
        for value, text in options:
            if hasattr(Gtk, "RadioButton"):
                button = Gtk.RadioButton.new_with_label_from_widget(leader, text)
            else:
                button = Gtk.CheckButton(label=text)
                if leader is not None:
                    button.set_group(leader)
            if leader is None:
                leader = button
            button.connect("toggled", self._on_radio_toggled, field, value)
            buttons[value] = button
            _add(row, button)

        _add(container, row)
        return buttons

    def _build_groups(self, outer):
        Gtk = self.Gtk
        columns = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=24)
        left = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        right = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)

        # Every group always holds a value: no "unset" option, the defaults
        # from tags.json (or the first entry) are preselected.
        self.device_buttons = self._radio_group(
            left, "device", [(v, v) for v in self.config["devices"]], "Appareil")
        self.place_buttons = self._radio_group(
            left, "place", [(v, v) for v in self.config["places"]], "Lieu")
        self.share_buttons = self._radio_group(
            left, "share", [(v, v) for v in self.config["shares"]], "Partage")
        self.obligation_buttons = self._radio_group(
            left, "obligation",
            [(v, v) for v in self.config["obligations"]], "Réel")
        self.priority_buttons = self._radio_group(
            right, "priority",
            [(p["tag"], p["label"]) for p in self.config["priorities"]],
            "Priorité")

        estimate_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        estimate_label = Gtk.Label(label="Temps", xalign=0)
        estimate_label.set_width_chars(9)
        _add(estimate_row, estimate_label)
        self.estimate_entry = Gtk.Entry()
        self.estimate_entry.set_width_chars(8)
        self.estimate_entry.set_placeholder_text("15, 1.5h…")
        self.estimate_entry.connect("changed", self._on_estimate_changed)
        _add(estimate_row, self.estimate_entry)
        _add(right, estimate_row)

        _add(columns, left)
        _add(columns, right)
        _add(outer, columns)

    # -- extras ------------------------------------------------------------ #

    def _build_extras(self, outer):
        Gtk = self.Gtk
        frame = Gtk.Frame(label="En plus")
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        for setter in ("set_margin_start", "set_margin_end",
                       "set_margin_top", "set_margin_bottom"):
            getattr(box, setter)(8)

        toggles = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        self.extra_checks = {}
        for key, label in (("today", "À la liste du jour"),
                           ("tomorrow", "Pour demain")):
            check = Gtk.CheckButton(label=label)
            check.connect("toggled", self._on_extra_toggled, key)
            self.extra_checks[key] = check
            _add(toggles, check)

        self.label_checks = {}
        for label in self.config["labels"]:
            check = Gtk.CheckButton(label=label)
            check.connect("toggled", self._on_label_toggled, label)
            self.label_checks[label] = check
            _add(toggles, check)
        _add(box, toggles)

        entries = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        self.days_entry = self._labelled_entry(
            entries, "Dans N jours", self._on_days_changed, 5)
        self.note_entry = self._labelled_entry(
            entries, "Note", self._on_note_changed, 26)
        self.reward_entry = self._labelled_entry(
            entries, "Récompense", self._on_reward_changed, 6)
        _add(box, entries)

        _set_child(frame, box)
        _add(outer, frame)

    def _labelled_entry(self, box, label, handler, width):
        Gtk = self.Gtk
        text = Gtk.Label(label=label, xalign=0)
        _add(box, text)
        entry = Gtk.Entry()
        entry.set_width_chars(width)
        entry.connect("changed", handler)
        _add(box, entry)
        return entry

    def _build_hint(self, outer):
        Gtk = self.Gtk
        hint = Gtk.Label(
            label="Entrée enregistrer · Échap ignorer · Ctrl+R réappliquer la "
                  "règle · Ctrl+1 catégories · Ctrl+2 projets",
            xalign=0)
        _set_wrap(hint)
        _add(outer, hint)

    def _build_buttons(self, outer):
        Gtk = self.Gtk
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        row.set_halign(Gtk.Align.END)

        cancel = Gtk.Button(label="Ignorer")
        cancel.connect("clicked", lambda _b: self.cancel())
        save = Gtk.Button(label="Enregistrer")
        if hasattr(save, "add_css_class"):
            save.add_css_class("suggested-action")
        save.connect("clicked", lambda _b: self.save())

        _add(row, cancel)
        _add(row, save)
        _add(outer, row)

    # -- widget events ----------------------------------------------------- #

    def _on_radio_toggled(self, button, field, value):
        if self._updating or not button.get_active():
            return
        self.state.set_field(field, value)
        self._refresh()

    def _on_estimate_changed(self, entry):
        if self._updating:
            return
        self.state.set_field("estimate", entry.get_text().strip())

    def _on_extra_toggled(self, check, key):
        if not self._updating:
            self.state.extras[key] = check.get_active()

    def _on_label_toggled(self, check, label):
        if not self._updating:
            self.state.extras["labels"][label] = check.get_active()

    def _on_days_changed(self, entry):
        if not self._updating:
            self.state.extras["days"] = entry.get_text()

    def _on_note_changed(self, entry):
        if not self._updating:
            self.state.extras["note"] = entry.get_text()

    def _on_reward_changed(self, entry):
        if not self._updating:
            self.state.extras["reward"] = entry.get_text()

    def _refresh(self):
        """Push the state into the widgets without echoing back as 'manual'."""
        self._updating = True
        try:
            for buttons, field in ((self.device_buttons, "device"),
                                   (self.place_buttons, "place"),
                                   (self.share_buttons, "share"),
                                   (self.obligation_buttons, "obligation"),
                                   (self.priority_buttons, "priority")):
                value = self.state.values.get(field, "")
                if value not in buttons:      # e.g. a stale value in tags.json
                    value = next(iter(buttons))
                buttons[value].set_active(True)

            self.estimate_entry.set_text(self.state.values.get("estimate", ""))

            extras = self.state.extras
            self.extra_checks["today"].set_active(extras["today"])
            self.extra_checks["tomorrow"].set_active(extras["tomorrow"])
            for label, check in self.label_checks.items():
                check.set_active(bool(extras["labels"].get(label)))
            self.days_entry.set_text(extras["days"])
            self.note_entry.set_text(extras["note"])
            self.reward_entry.set_text(extras["reward"])

            self.rule_label.set_text(
                describe_rule(self.state.category, self.state.rule,
                              self.state.manual))
            self._sync_picker_selection()
        finally:
            self._updating = False

        self._refresh_counter()

    def _sync_picker_selection(self):
        """Keep the highlighted row in step with the selected category."""
        self._building = True
        try:
            for listbox in (self.category_list, self.project_list):
                match = None
                for row in self._rows(listbox):
                    label = row.get_child()
                    if label is not None and label.get_text() == self.state.category:
                        match = row
                        break
                if match is not None:
                    listbox.select_row(match)
                else:
                    listbox.unselect_all()
        finally:
            self._building = False

    def _refresh_counter(self):
        mode = self.args.mode
        if mode == "list":
            total = len(self.items)
            self.counter.set_text("%d / %d" % (min(self.index + 1, total), total))
            if self.name_label is not None:
                current = self.items[self.index] if self.index < total else ""
                self.name_label.set_text(current)
        elif mode == "similar":
            self.counter.set_text("exemple · %d tâche(s)" % len(self.items))
            if self.name_label is not None:
                self.name_label.set_text(self.items[0])
        elif mode == "prompt":
            self.counter.set_text("%d ajoutée(s)" % self.emitted)

    # -- keyboard ---------------------------------------------------------- #

    def _install_keys(self):
        Gtk = self.Gtk
        if hasattr(Gtk, "EventControllerKey"):
            controller = Gtk.EventControllerKey()
            controller.set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
            controller.connect(
                "key-pressed",
                lambda _c, keyval, _code, mask: self._handle_key(keyval, mask))
            self.window.add_controller(controller)
        else:
            self.window.connect("key-press-event",
                                lambda _w, event:
                                    self._handle_key(event.keyval, event.state))

    def _handle_key(self, keyval, state_mask):
        Gdk = self.Gdk
        control = bool(state_mask & Gdk.ModifierType.CONTROL_MASK)

        if keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            self.save()
            return True
        if keyval == Gdk.KEY_Escape:
            self.cancel()
            return True
        if control and keyval in (Gdk.KEY_r, Gdk.KEY_R):
            self.state.reapply()
            self._refresh()
            return True
        if control and keyval in (Gdk.KEY_1, Gdk.KEY_2):
            self.notebook.set_current_page(0 if keyval == Gdk.KEY_1 else 1)
            return True
        return False

    # -- actions ----------------------------------------------------------- #

    def save(self):
        mode = self.args.mode

        # Category and time estimate are mandatory; the rest always holds a
        # value because every group has a default.
        if not self.state.category:
            self.notebook.set_current_page(0)
            self.category_search.grab_focus()
            return
        # Read the estimate from the widget: it is the one mandatory free-text
        # field, so what is on screen is what gets saved.
        estimate = self.estimate_entry.get_text().strip()
        if not estimate:
            self.estimate_entry.grab_focus()
            return
        self.state.values["estimate"] = estimate

        if mode == "similar":
            tagging = self.state.compose()
            for title in self.items:
                self._emit(title, tagging)
            self.quit()
            return

        if mode == "list":
            if self.index >= len(self.items):
                self.quit()
                return
            self._emit(self.items[self.index], self.state.compose())
            self.index += 1
            if self.index >= len(self.items):
                self.quit()
                return
            self.state.reset()
            self._refresh()
            return

        title = clean_title(self.name_entry.get_text())
        if not title:
            return
        self._emit(title, self.state.compose())

        if mode == "single":
            self.quit()
            return

        # prompt: reset and wait for the next task
        self.name_entry.set_text("")
        self.state.reset()
        self._refresh()
        self.name_entry.grab_focus()

    def _emit(self, title, tagging):
        print("%s\t%s" % (clean_title(title), tagging), flush=True)
        self.emitted += 1

    def cancel(self):
        self.quit()

    def quit(self):
        if self._quitting:
            return
        self._quitting = True
        self.window.destroy()
        self.loop.quit()

    # -- main loop --------------------------------------------------------- #

    def run(self):
        if hasattr(self.window, "show_all"):
            self.window.show_all()
        self.window.present()

        if self.name_entry is not None:
            self.name_entry.grab_focus()
        self._refresh_counter()

        if self.GTK4:
            self.window.connect("close-request", self._on_close_request)
        else:
            self.window.connect("destroy", lambda _w: self.loop.quit())

        self.loop.run()

    def _on_close_request(self, _window):
        self.loop.quit()
        return False


def parse_args(argv):
    parser = argparse.ArgumentParser(
        prog="TagDialog.py",
        description="Tag Amazing Marvin tasks; one line per task on stdout.",
        allow_abbrev=False,
    )
    parser.add_argument("--mode", required=True,
                        choices=("single", "prompt", "list", "similar"))
    parser.add_argument("--list-file", default=None,
                        help="task list for --mode list/similar")
    parser.add_argument("--name", default="",
                        help="prefilled task name (single/prompt)")
    parser.add_argument("--heading", default="Nom de la tâche")
    parser.add_argument("--marvin", default="marvin",
                        help="marvin CLI used to list projects")
    parser.add_argument("--config", default=None,
                        help="tags.json (default: next to this script)")
    args = parser.parse_args(argv)

    if args.mode in ("list", "similar") and not args.list_file:
        parser.error("--list-file is required for --mode %s" % args.mode)
    return args


def main(argv=None):
    args = parse_args(argv)
    config_path = Path(args.config) if args.config else \
        Path(__file__).resolve().parent / "tags.json"

    try:
        config = load_config(config_path)
    except Exception as error:                       # noqa: BLE001 - report
        print("TagDialog: cannot read %s: %s" % (config_path, error),
              file=sys.stderr)
        return 2

    items = []
    if args.mode in ("list", "similar"):
        try:
            items = read_items(args.list_file)
        except OSError as error:
            print("TagDialog: cannot read %s: %s" % (args.list_file, error),
                  file=sys.stderr)
            return 2
        if not items:
            print("TagDialog: %s is empty" % args.list_file, file=sys.stderr)
            return 2

    try:
        Gtk, Gdk, _version = load_gtk()
    except Exception as error:                       # noqa: BLE001 - report
        print("TagDialog: GTK bindings unavailable: %s" % error, file=sys.stderr)
        print("  Debian/Ubuntu: sudo apt install python3-gi gir1.2-gtk-3.0",
              file=sys.stderr)
        print("  Arch: sudo pacman -S python-gobject gtk4", file=sys.stderr)
        return 2

    from gi.repository import GLib

    dialog = TagDialog(args, config, items, Gtk, Gdk, GLib)
    dialog.run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
