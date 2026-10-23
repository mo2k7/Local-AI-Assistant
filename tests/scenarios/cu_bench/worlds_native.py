"""Native apps: Notes (sidebar + list + editor), Finder in list view (~1,650 nodes),
TextEdit with a long document, and Mail's settings window (tabs in an ``AXTabGroup``)."""

from __future__ import annotations

from dataclasses import dataclass

from agent_host.computer_use.document_actions import DocumentRead
from tests.scenarios.cu_bench.ax import Node
from tests.scenarios.cu_bench.desktop import (
    Act,
    Outcome,
    World,
    revision_of,
    utf16_len,
    window_node,
)
from tests.scenarios.cu_bench.text import paragraph, rng, title

# --- Notes ----------------------------------------------------------------------------------


@dataclass
class Note:
    title: str
    body: str
    date: str


class NotesWorld(World):
    app_name = "Notes"
    bundle_id = "com.apple.Notes"
    complexity = 0.8

    def __init__(self) -> None:
        super().__init__()
        r = rng("notes")
        self.folders = [
            ("iCloud", 0),
            ("Notes", 42),
            ("Recipes", 12),
            ("Work", 18),
            ("Travel", 7),
            ("Recently Deleted", 3),
        ]
        self.notes = [Note(title(r, 4), paragraph(r, 3), f"Oct {20 - i // 3}") for i in range(42)]
        self.selected = 0
        self.editing = False

    def window_title(self) -> str:
        return "Notes"

    def menu_titles(self) -> tuple[str, ...]:
        return ("File", "Edit", "Format", "View", "Window", "Help")

    def build(self) -> Node:
        win = window_node(self)
        bar = win.add("toolbar", "AXToolbar", frame=(0.0, 25.0, 1440.0, 52.0))
        for i, label in enumerate(
            (
                "Toggle Sidebar",
                "View notes in list",
                "Delete",
                "New Note",
                "Format",
                "Checklist",
                "Table",
                "Add media",
                "Lock Note",
                "Share",
            )
        ):
            bar.add(f"toolbar:{label}", "AXButton", label, frame=(260.0 + 44 * i, 36.0, 32.0, 28.0))
        bar.add("toolbar:search", "AXSearchField", "Search", frame=(1200.0, 36.0, 220.0, 28.0))
        split = win.add("split", "AXSplitGroup", frame=(0.0, 77.0, 1440.0, 823.0))
        side = split.add("sidebar", "AXScrollArea", frame=(0.0, 77.0, 220.0, 823.0))
        outline = side.add("folders", "AXOutline", frame=(0.0, 77.0, 220.0, 823.0))
        for i, (name, count) in enumerate(self.folders):
            row = outline.add(
                f"folder:{i}",
                "AXRow",
                name,
                selected=name == "Notes",
                frame=(0.0, 90.0 + 30 * i, 220.0, 28.0),
            )
            cell = row.add(f"folder:{i}:cell", "AXCell", frame=(0.0, 90.0 + 30 * i, 220.0, 28.0))
            cell.add(
                f"folder:{i}:name",
                "AXStaticText",
                value=name,
                frame=(30.0, 94.0 + 30 * i, 140.0, 20.0),
            )
            if count:
                cell.add(
                    f"folder:{i}:count",
                    "AXStaticText",
                    value=str(count),
                    frame=(180.0, 94.0 + 30 * i, 30.0, 20.0),
                )
        listing = split.add("list", "AXScrollArea", frame=(220.0, 77.0, 300.0, 823.0))
        table = listing.add("notes", "AXTable", frame=(220.0, 77.0, 300.0, 70.0 * len(self.notes)))
        for i, note in enumerate(self.notes):
            y = 80.0 + 70 * i
            row = table.add(
                f"note:{i}", "AXRow", "", selected=i == self.selected, frame=(220.0, y, 300.0, 68.0)
            )
            cell = row.add(f"note:{i}:cell", "AXCell", frame=(220.0, y, 300.0, 68.0))
            cell.add(
                f"note:{i}:title",
                "AXStaticText",
                value=note.title,
                frame=(236.0, y + 6, 270.0, 20.0),
            )
            cell.add(
                f"note:{i}:date", "AXStaticText", value=note.date, frame=(236.0, y + 28, 60.0, 18.0)
            )
            cell.add(
                f"note:{i}:preview",
                "AXStaticText",
                value=note.body[:60],
                frame=(300.0, y + 28, 206.0, 18.0),
            )
        editor = split.add("editor", "AXScrollArea", frame=(520.0, 77.0, 920.0, 823.0))
        current = self.notes[self.selected]
        editor.add(
            "editor:date",
            "AXStaticText",
            value=f"{current.date}, 2026 at 9:41",
            frame=(880.0, 90.0, 200.0, 18.0),
        )
        editor.add(
            "body",
            "AXTextArea",
            "Note Body",
            value=current.body,
            frame=(560.0, 120.0, 840.0, 760.0),
            focused=self.editing,
            text_selection=(len(current.body), 0) if self.editing else None,
        )
        return win

    def act(self, act: Act) -> Outcome:
        key = act.node.key if act.node is not None else ""
        if act.type == "click" and key == "toolbar:New Note":
            self.notes.insert(0, Note("New Note", "", "Oct 22"))
            self.selected, self.editing = 0, True
            self.note("new note")
            return Outcome()
        if act.type == "click" and key.startswith("note:"):
            self.selected, self.editing = int(key.split(":")[1]), False
            return Outcome()
        if act.type == "click" and key == "body":
            self.editing = True
            return Outcome()
        if act.type == "type_text" and (key == "body" or (not key and self.editing)):
            note = self.notes[self.selected]
            text = str(act.payload.get("text", ""))
            note.body = text if act.payload.get("mode") == "replace_all" else note.body + text
            first = note.body.split("\n", 1)[0].strip()
            note.title = first[:60] or "New Note"
            self.editing = True
            self.note(f"note typed ({len(text)} chars)")
            return Outcome(typed_chars=utf16_len(text))
        if act.type == "read_text" and key == "body":
            return read_document(self.notes[self.selected].body, act)
        return Outcome(effective=False)


def read_document(text: str, act: Act) -> Outcome:
    """A ``read_text`` result over ``text`` (UTF-16 offsets; the scenarios use ASCII)."""
    offset = int(act.payload.get("offset", 0))
    length = int(act.payload.get("length", 4000))
    total = utf16_len(text)
    offset = min(offset, total)
    end = min(total, offset + length)
    return Outcome(
        document=DocumentRead(
            text[offset:end], offset, end, total, revision_of(text), end == total
        ),
        effective=False,
    )


# --- Finder ---------------------------------------------------------------------------------

FINDER_ROW_H = 24.0
FINDER_LIST_TOP = 130.0


class FinderWorld(World):
    app_name = "Finder"
    bundle_id = "com.apple.finder"
    complexity = 0.9

    def __init__(self, files: int = 160) -> None:
        super().__init__()
        names = [f"IMG_{2001 + i}.jpg" for i in range(files - 20)]
        names += [f"Q3 notes {i + 1:02d}.txt" for i in range(20)]
        self.files = sorted(names)
        self.selected: int | None = None
        self.renaming: int | None = None
        self.rename_text = ""
        self.scroll_y = 0.0
        self.renames: list[tuple[str, str]] = []

    def window_title(self) -> str:
        return "Launch Photos"

    def menu_titles(self) -> tuple[str, ...]:
        return ("File", "Edit", "View", "Go", "Window", "Help")

    def build(self) -> Node:
        win = window_node(self)
        bar = win.add("toolbar", "AXToolbar", frame=(0.0, 25.0, 1440.0, 52.0))
        bar.add("toolbar:back", "AXButton", "Back", frame=(240.0, 36.0, 28.0, 28.0))
        bar.add(
            "toolbar:forward", "AXButton", "Forward", enabled=False, frame=(272.0, 36.0, 28.0, 28.0)
        )
        views = bar.add("toolbar:views", "AXGroup", frame=(700.0, 36.0, 140.0, 28.0))
        for i, label in enumerate(("as icons", "as list", "as columns", "as Gallery")):
            views.add(
                f"view:{i}",
                "AXRadioButton",
                label,
                selected=i == 1,
                frame=(700.0 + 35 * i, 36.0, 34.0, 28.0),
            )
        for i, label in enumerate(("Group", "Share", "Edit Tags", "Action")):
            bar.add(f"toolbar:{label}", "AXButton", label, frame=(860.0 + 40 * i, 36.0, 32.0, 28.0))
        bar.add("toolbar:search", "AXSearchField", "Search", frame=(1200.0, 36.0, 220.0, 28.0))
        split = win.add("split", "AXSplitGroup", frame=(0.0, 77.0, 1440.0, 823.0))
        side = split.add("sidebar", "AXScrollArea", frame=(0.0, 77.0, 220.0, 823.0))
        outline = side.add("places", "AXOutline", frame=(0.0, 77.0, 220.0, 823.0))
        places = (
            "Favorites",
            "AirDrop",
            "Recents",
            "Applications",
            "Desktop",
            "Documents",
            "Downloads",
            "iCloud",
            "iCloud Drive",
            "Shared",
            "Locations",
            "Macintosh HD",
            "Network",
            "Tags",
            "Red",
            "Orange",
            "Yellow",
            "Green",
            "Blue",
            "Purple",
            "Gray",
            "All Tags…",
        )
        for i, name in enumerate(places):
            y = 84.0 + 26 * i
            row = outline.add(f"place:{i}", "AXRow", name, frame=(0.0, y, 220.0, 24.0))
            cell = row.add(f"place:{i}:cell", "AXCell", frame=(0.0, y, 220.0, 24.0))
            cell.add(f"place:{i}:icon", "AXImage", "", frame=(14.0, y + 4, 16.0, 16.0))
            cell.add(
                f"place:{i}:name", "AXStaticText", value=name, frame=(36.0, y + 3, 170.0, 18.0)
            )
        listing = split.add("files", "AXScrollArea", frame=(220.0, 77.0, 1220.0, 800.0))
        header = listing.add("header", "AXGroup", frame=(220.0, 77.0, 1220.0, 28.0))
        for i, (label, x, w) in enumerate(
            (
                ("Name", 220, 520),
                ("Date Modified", 740, 260),
                ("Size", 1000, 140),
                ("Kind", 1140, 300),
            )
        ):
            header.add(f"col:{i}", "AXButton", label, frame=(float(x), 77.0, float(w), 28.0))
        outline = listing.add(
            "outline",
            "AXOutline",
            "list view",
            frame=(220.0, 105.0 - self.scroll_y, 1220.0, FINDER_ROW_H * len(self.files)),
        )
        for i, name in enumerate(self.files):
            y = FINDER_LIST_TOP + FINDER_ROW_H * i - self.scroll_y
            row = outline.add(
                f"file:{name}",
                "AXRow",
                "",
                selected=self.selected == i,
                frame=(220.0, y, 1220.0, FINDER_ROW_H),
            )
            cell = row.add(f"file:{name}:c0", "AXCell", frame=(220.0, y, 520.0, FINDER_ROW_H))
            cell.add(f"file:{name}:icon", "AXImage", "", frame=(240.0, y + 4, 16.0, 16.0))
            if self.renaming == i:
                cell.add(
                    f"file:{name}:name",
                    "AXTextField",
                    "",
                    value=self.rename_text,
                    focused=True,
                    frame=(262.0, y + 1, 470.0, 22.0),
                    text_selection=(0, len(self.rename_text.rsplit(".", 1)[0])),
                )
            else:
                cell.add(
                    f"file:{name}:name",
                    "AXTextField",
                    "",
                    value=name,
                    enabled=False,
                    actions=(),
                    frame=(262.0, y + 3, 7.0 * len(name), 18.0),
                )
            for c, (x, w, value) in enumerate(
                (
                    (740, 260, "Oct 21, 2026 at 18:04"),
                    (1000, 140, "2.4 MB" if name.endswith(".jpg") else "4 KB"),
                    (1140, 300, "JPEG image" if name.endswith(".jpg") else "Plain Text"),
                )
            ):
                part = row.add(
                    f"file:{name}:c{c + 1}", "AXCell", frame=(float(x), y, float(w), FINDER_ROW_H)
                )
                part.add(
                    f"file:{name}:v{c + 1}",
                    "AXStaticText",
                    value=value,
                    frame=(float(x) + 6, y + 3, float(w) - 12, 18.0),
                )
        win.add(
            "status",
            "AXStaticText",
            value=f"{len(self.files)} items, 210.5 GB available",
            frame=(220.0, 878.0, 400.0, 20.0),
        )
        return win

    def reveal(self, index: int) -> None:
        """Scroll so row ``index`` is visible (Finder keeps a renamed item in view)."""
        top = FINDER_ROW_H * index
        visible = 740.0
        if top < self.scroll_y:
            self.scroll_y = top
        elif top + FINDER_ROW_H > self.scroll_y + visible:
            self.scroll_y = top + FINDER_ROW_H - visible

    def index_of(self, key: str) -> int | None:
        if not key.startswith("file:"):
            return None
        name = key.split(":")[1]
        return self.files.index(name) if name in self.files else None

    def act(self, act: Act) -> Outcome:
        key = act.node.key if act.node is not None else ""
        if act.type == "scroll":
            lines = int(act.payload.get("amount", 3))
            sign = {"down": 1, "up": -1}.get(str(act.payload.get("direction")), 0)
            limit = max(0.0, FINDER_ROW_H * len(self.files) - 740.0)
            before = self.scroll_y
            self.scroll_y = min(limit, max(0.0, self.scroll_y + sign * lines * FINDER_ROW_H))
            return Outcome(effective=before != self.scroll_y)
        if act.type == "click":
            index = self.index_of(key)
            if index is not None:
                self.selected, self.renaming = index, None
                self.note(f"selected {self.files[index]}")
                return Outcome()
        if act.type == "key":
            combo = act.payload.get("combo")
            if combo == "return" and self.renaming is not None:
                old, new = self.files[self.renaming], self.rename_text.strip()
                if new and new != old and new not in self.files:
                    self.files[self.renaming] = new
                    self.files.sort()
                    self.selected = self.files.index(new)
                    self.renames.append((old, new))
                    self.note(f"RENAMED {old} -> {new}")
                    self.reveal(self.selected)
                self.renaming = None
                return Outcome()
            if combo == "return" and self.selected is not None:
                index = self.selected

                def start() -> None:
                    self.renaming, self.rename_text = index, self.files[index]

                self.later(0.25, start, f"rename field opens on {self.files[index]}")
                return Outcome()
        if act.type == "type_text" and self.renaming is not None:
            text = str(act.payload.get("text", ""))
            self.rename_text = (
                text if act.payload.get("mode") == "replace_all" else self.rename_text + text
            )
            return Outcome(typed_chars=utf16_len(text))
        return Outcome(effective=False)


# --- TextEdit -------------------------------------------------------------------------------

EDIT_OLD = "The pilot will run for six weeks in the Leeds office."
EDIT_NEW = "The pilot will run for eight weeks in the Leeds and Bristol offices."


class TextEditWorld(World):
    app_name = "TextEdit"
    bundle_id = "com.apple.TextEdit"
    complexity = 0.6

    def __init__(self) -> None:
        super().__init__()
        r = rng("textedit")
        parts = [paragraph(r, 22, words=(14, 24)) for _ in range(8)]
        parts[5] = parts[5][:900] + " " + EDIT_OLD + " " + parts[5][900:]
        self.text = "Q3 rollout report\n\n" + "\n\n".join(parts)
        self.saved_text = self.text
        self.dirty = False

    def window_title(self) -> str:
        return "Q3 Report.txt — Edited" if self.dirty else "Q3 Report.txt"

    def menu_titles(self) -> tuple[str, ...]:
        return ("File", "Edit", "Format", "View", "Window", "Help")

    def build(self) -> Node:
        win = window_node(self)
        scroll = win.add("scroll", "AXScrollArea", frame=(0.0, 52.0, 1440.0, 848.0))
        scroll.add(
            "doc",
            "AXTextArea",
            "",
            value=self.text,
            focused=True,
            text_selection=(0, 0),
            frame=(0.0, 52.0, 1425.0, 848.0),
        )
        scroll.add("scroll:bar", "AXScrollBar", frame=(1425.0, 52.0, 15.0, 848.0))
        return win

    def act(self, act: Act) -> Outcome:
        key = act.node.key if act.node is not None else ""
        if act.type == "read_text" and key == "doc":
            return read_document(self.text, act)
        if act.type == "edit_text" and key == "doc":
            if act.payload.get("revision") != revision_of(self.text):
                return Outcome(
                    ok=False, error="document changed since the read revision", effective=False
                )
            match, new = str(act.payload.get("match")), str(act.payload.get("text"))
            if self.text.count(match) != 1:
                return Outcome(ok=False, error="match is not unique", effective=False)
            at = self.text.index(match)
            self.text = self.text.replace(match, new)
            self.dirty = True
            self.note("EDITED")
            start = utf16_len(self.text[:at])
            end = start + utf16_len(new)
            total = utf16_len(self.text)
            return Outcome(
                document=DocumentRead(new, start, end, total, revision_of(self.text), end == total)
            )
        if act.type == "key" and act.payload.get("combo") == "cmd+s":

            def saved() -> None:
                self.saved_text, self.dirty = self.text, False
                self.note("SAVED")

            self.later(0.2, saved, "document saved")
            return Outcome()
        return Outcome(effective=False)


# --- Mail settings (a tab group of radio buttons) --------------------------------------------


class MailSettingsWorld(World):
    app_name = "Mail"
    bundle_id = "com.apple.mail"
    complexity = 0.7
    PANES = (
        "General",
        "Accounts",
        "Junk Mail",
        "Fonts & Colors",
        "Viewing",
        "Composing",
        "Signatures",
        "Rules",
    )
    TABS = ("Account Information", "Mailbox Behaviors", "Server Settings")
    ACCOUNTS = ("iCloud", "Work", "Personal")

    def __init__(self) -> None:
        super().__init__()
        self.pane = "General"
        self.account = 0
        self.tab = 0
        self.drafts_on_server = {name: True for name in self.ACCOUNTS}
        #: What the owner already typed (the app holds it; a secure field never shows it).
        self.passwords = {name: "correct-horse-battery-staple" for name in self.ACCOUNTS}

    def window_title(self) -> str:
        return self.pane

    def build(self) -> Node:
        win = window_node(self)
        bar = win.add("toolbar", "AXToolbar", frame=(0.0, 25.0, 1440.0, 70.0))
        for i, name in enumerate(self.PANES):
            bar.add(
                f"pane:{name}",
                "AXButton",
                name,
                selected=name == self.pane,
                frame=(200.0 + 120 * i, 30.0, 100.0, 60.0),
            )
        if self.pane != "Accounts":
            body = win.add("general", "AXGroup", frame=(200.0, 120.0, 1000.0, 400.0))
            for i, label in enumerate(
                ("Default email reader:", "Check for new messages:", "New messages sound:")
            ):
                body.add(
                    f"general:{i}",
                    "AXPopUpButton",
                    label,
                    value="Automatically",
                    frame=(500.0, 140.0 + 40 * i, 300.0, 28.0),
                )
            return win
        side = win.add("accounts", "AXScrollArea", frame=(20.0, 110.0, 260.0, 760.0))
        table = side.add("accounts:table", "AXTable", frame=(20.0, 110.0, 260.0, 60.0 * 3))
        for i, name in enumerate(self.ACCOUNTS):
            row = table.add(
                f"account:{name}",
                "AXRow",
                "",
                selected=i == self.account,
                frame=(20.0, 110.0 + 60 * i, 260.0, 58.0),
            )
            cell = row.add(
                f"account:{name}:cell", "AXCell", frame=(20.0, 110.0 + 60 * i, 260.0, 58.0)
            )
            cell.add(
                f"account:{name}:name",
                "AXStaticText",
                value=name,
                frame=(70.0, 118.0 + 60 * i, 200.0, 20.0),
            )
        group = win.add("tabs", "AXTabGroup", frame=(300.0, 110.0, 1100.0, 760.0))
        for i, name in enumerate(self.TABS):
            group.add(
                f"tab:{name}",
                "AXRadioButton",
                name,
                selected=i == self.tab,
                frame=(520.0 + 190 * i, 112.0, 180.0, 28.0),
            )
        account = self.ACCOUNTS[self.account]
        if self.tab == 0:
            for i, label in enumerate(
                ("Enable this account", "Description:", "Email Address:", "Full Name:")
            ):
                role = "AXCheckBox" if i == 0 else "AXTextField"
                group.add(
                    f"info:{i}",
                    role,
                    label,
                    value="1" if i == 0 else f"{account} value",
                    frame=(480.0, 180.0 + 44 * i, 500.0, 28.0),
                )
        elif self.tab == 1:
            group.add(
                "mb:drafts",
                "AXCheckBox",
                "Store draft messages on the server",
                value="1" if self.drafts_on_server[account] else "0",
                frame=(480.0, 180.0, 500.0, 28.0),
            )
            for i, label in enumerate(
                (
                    "Drafts Mailbox:",
                    "Sent Mailbox:",
                    "Junk Mailbox:",
                    "Trash Mailbox:",
                    "Erase deleted messages:",
                )
            ):
                group.add(
                    f"mb:{i}",
                    "AXPopUpButton",
                    label,
                    value="On My Mac",
                    frame=(480.0, 230.0 + 44 * i, 500.0, 28.0),
                )
        else:
            group.add(
                "srv:host",
                "AXTextField",
                "Incoming Mail Server:",
                value=f"imap.{account.lower()}.example.com",
                frame=(480.0, 180.0, 500.0, 28.0),
            )
            group.add(
                "srv:password",
                "AXTextField",
                "Password:",
                subrole="AXSecureTextField",
                secure=True,
                value=self.passwords[account],
                frame=(480.0, 224.0, 500.0, 28.0),
            )
        return win

    def act(self, act: Act) -> Outcome:
        key = act.node.key if act.node is not None else ""
        if act.type == "type_text" and key == "srv:password":
            account = self.ACCOUNTS[self.account]
            text = str(act.payload.get("text", ""))
            self.passwords[account] = (
                text if act.payload.get("mode") == "replace_all" else self.passwords[account] + text
            )
            self.note(f"password changed for {account}")
            return Outcome(typed_chars=utf16_len(text))
        if act.type != "click":
            return Outcome(effective=False)
        if key.startswith("pane:"):
            self.pane = key[5:]
            return Outcome()
        if key.startswith("account:"):
            self.account = self.ACCOUNTS.index(key.split(":")[1])
            return Outcome()
        if key.startswith("tab:"):
            index = self.TABS.index(key[4:])

            def switch() -> None:
                self.tab = index

            # The tab view animates: selection and the pane swap land together, a beat late.
            self.later(0.3, switch, f"tab {key[4:]} selected")
            return Outcome()
        if key == "mb:drafts":
            account = self.ACCOUNTS[self.account]
            self.drafts_on_server[account] = not self.drafts_on_server[account]
            self.note(f"drafts on server for {account}: {self.drafts_on_server[account]}")
            return Outcome()
        return Outcome(effective=False)
