"""The benchmark's scripted tasks (6-25 steps each) over the simulated apps.

Each scenario names its task as the owner would type it, sets up the desktop, gives the
scripted model its goals (what it is trying to get done next and how it would know), and
judges success from the apps' own state (ground truth), never from what the agent said.
"""

from __future__ import annotations

from agent_host.computer_use.guard import GuardVerdict
from agent_host.computer_use.live_session import SessionOutcome
from tests.scenarios.cu_bench.brain import (
    Call,
    El,
    Goal,
    Memory,
    Pick,
    Target,
    View,
    click,
    done_call,
    key,
    note,
    row_of,
    step_done,
    type_into,
)
from tests.scenarios.cu_bench.desktop import Desktop
from tests.scenarios.cu_bench.runner import Scenario
from tests.scenarios.cu_bench.worlds_native import (
    EDIT_NEW,
    EDIT_OLD,
    FinderWorld,
    MailSettingsWorld,
    NotesWorld,
    TextEditWorld,
)
from tests.scenarios.cu_bench.worlds_web import (
    ARTICLE_FACTS,
    ARTICLE_TITLE,
    LIMIT_LINE,
    REVIEW_COMMENT,
    TARGET_SENDER,
    TARGET_SUBJECT,
    VENUE_SENTENCE,
    ArticleWorld,
    MailWorld,
    PullRequestWorld,
)


def approve(*categories: str, task: bool = False):
    """The fake owner: approve these guard categories, deny everything else. With ``task``,
    "Allow for this task" is chosen wherever the card offers it, otherwise "Allow once"."""

    def decide(verdict: GuardVerdict) -> str:
        if verdict.category.value not in categories:
            return "deny"
        return "task" if task and verdict.allow_for_task_permitted else "once"

    return decide


def step(n: int, evidence: str) -> Call:
    return note(
        "complete_step", intent=f"Mark step {n} done", step_id=f"step-{n}", evidence=evidence
    )


def plan(*steps: str) -> Call:
    return note("set_plan", intent="Record the requirements", steps=list(steps))


def once(m: Memory, flag: str, calls: list[Call]) -> list[Call]:
    """``calls`` the first time only (a plan is set once)."""
    if flag in m.flags:
        return []
    m.flags.add(flag)
    return calls


def world(desktop: Desktop, kind: type) -> object:
    return next(w for w in desktop.worlds.values() if isinstance(w, kind))


# --- 1. research an article and take notes (Safari -> Notes) --------------------------------

NOTE_TEXT = (
    "Battery recycling\n- Cobalt: 95% recovered in the first year\n"
    "- Volume: 20,000 tonnes a year\n- Cost: down 38% per tonne since 2023"
)
_FACT_EVIDENCE = {"cobalt": "95% of the cobalt", "tonnes": "20,000 tonnes", "costs": "fell 38%"}


def _scroll_article() -> Call:
    return Call(
        "scroll",
        {"intent": "Read further down the article", "direction": "down", "amount": 18},
        Target("AXWebArea", ARTICLE_TITLE),
    )


def _fact(name: str, number: int, then: list[Call]) -> Goal:
    def calls(v: View, m: Memory) -> list[Call]:
        if v.find("AXStaticText", contains=_FACT_EVIDENCE[name]) is None:
            return [_scroll_article()]
        m.flags.add(f"fact:{name}")
        return [
            note("remember", intent=f"Keep the {name} figure", key=name, text=ARTICLE_FACTS[name]),
            step(number, _FACT_EVIDENCE[name]),
            *then,
        ]

    return Goal(
        f"find the {name} figure",
        lambda v, m: f"fact:{name}" in m.flags,
        calls,
        explore=True,
        max_tries=20,
    )


def research_goals() -> list[Goal]:
    return [
        Goal(
            "dismiss the cookie banner",
            lambda v, m: "plan" in m.flags and v.find("AXButton", "Reject all") is None,
            lambda v, m: [
                *once(
                    m,
                    "plan",
                    [
                        plan(
                            "Note the cobalt recovery figure",
                            "Note the yearly tonnes figure",
                            "Note the change in cost",
                            "Write the figures in a new note",
                        )
                    ],
                ),
                click("AXButton", "Reject all", "Dismiss the cookie banner"),
            ],
        ),
        _fact("cobalt", 1, [_scroll_article()]),
        _fact("tonnes", 2, [_scroll_article()]),
        _fact("costs", 3, [Call("open_app", {"intent": "Switch to Notes", "name": "Notes"})]),
        Goal(
            "open Notes",
            lambda v, m: v.app == "Notes",
            lambda v, m: [Call("open_app", {"intent": "Switch to Notes", "name": "Notes"})],
        ),
        Goal(
            "start a new note",
            lambda v, m: v.find(
                "AXTextArea", "Note Body", where=lambda e: "focused" in e.flags and e.value == ""
            )
            is not None
            or "typed" in m.flags,
            lambda v, m: [click("AXButton", "New Note", "Start a new note")],
        ),
        Goal(
            "write the note",
            lambda v, m: v.find("AXStaticText", value="Battery recycling") is not None,
            lambda v, m: (
                m.flags.add("typed"),
                [type_into("AXTextArea", "Note Body", NOTE_TEXT, "Write the three figures")],
            )[1],
        ),
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                step(4, "Battery recycling"),
                done_call(
                    "Saved the three key figures in a new note 'Battery recycling'.",
                    "Battery recycling",
                ),
            ],
        ),
    ]


def research_setup(desktop: Desktop) -> None:
    desktop.add(ArticleWorld(), front=True)
    desktop.add(NotesWorld())


def research_success(desktop: Desktop, outcome: SessionOutcome) -> bool:
    notes = world(desktop, NotesWorld)
    assert isinstance(notes, NotesWorld)
    made = [n for n in notes.notes if n.title == "Battery recycling"]
    return (
        outcome.ok and len(made) == 1 and all(x in made[0].body for x in ("95%", "20,000", "38%"))
    )


RESEARCH = Scenario(
    "research_to_notes",
    "Research an article, take notes (Safari to Notes)",
    "Read the battery recycling article open in Safari and save its three key figures (cobalt "
    "recovery, yearly tonnes, cost change) in a new note titled 'Battery recycling'.",
    research_setup,
    research_goals,
    research_success,
)


# --- 2. fill in and send a form (mail web app, guard card) ----------------------------------

TO, SUBJECT = "priya@example.org", "Q3 budget review"
BODY = "Hi Priya, the Q3 budget is ready for your review. Thanks, Sam"


def _fields_filled(v: View) -> bool:
    return (
        v.find("AXComboBox", "To recipients", value=TO) is not None
        and v.find("AXTextField", "Subject", value=SUBJECT) is not None
        and v.find("AXTextArea", "Message Body", value=BODY) is not None
    )


def _fill(intent: str, role: str, label: str, text: str) -> Call:
    typed = type_into(role, label, text, intent, mode="replace_all")
    return Call(
        typed.name,
        {**typed.args, "_expect": {"role": role, "label": label, "text": text}},
        typed.target,
    )


def send_goals() -> list[Goal]:
    return [
        Goal(
            "open a new message",
            lambda v, m: v.find("AXComboBox", "To recipients") is not None,
            lambda v, m: [
                *once(m, "plan", [plan("Fill in the message", "Send it")]),
                click("AXButton", "Compose", "Start a new message"),
            ],
        ),
        Goal(
            "fill in the message",
            lambda v, m: _fields_filled(v),
            lambda v, m: [
                Call(
                    "sequence",
                    {
                        "intent": "Fill in the recipient, subject and body",
                        "steps": [
                            _fill("Recipient", "AXComboBox", "To recipients", TO),
                            _fill("Subject", "AXTextField", "Subject", SUBJECT),
                            _fill("Body", "AXTextArea", "Message Body", BODY),
                        ],
                    },
                )
            ],
        ),
        Goal(
            "send it",
            lambda v, m: v.shows("Message sent"),
            lambda v, m: [
                *once(m, "step1", [step(1, SUBJECT)]),
                click("AXButton", "Send", "Send the email"),
            ],
        ),
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                step(2, "Message sent"),
                done_call(f"Sent '{SUBJECT}' to {TO}.", "Message sent"),
            ],
        ),
    ]


def send_success(desktop: Desktop, outcome: SessionOutcome) -> bool:
    mail = world(desktop, MailWorld)
    assert isinstance(mail, MailWorld)
    return outcome.ok and mail.sent == [{"to": TO, "subject": SUBJECT, "body": BODY}]


SEND = Scenario(
    "send_form",
    "Fill in and send an email (web form, guard card)",
    f"In the Mail tab, write to {TO} with the subject '{SUBJECT}' and the body '{BODY}' "
    "and send it.",
    lambda d: d.add(MailWorld(), front=True),
    send_goals,
    send_success,
    decide=approve("send_submit"),
)


# --- 3. rename files in Finder ---------------------------------------------------------------

RENAMES = (
    ("IMG_2041.jpg", "launch-stage.jpg"),
    ("IMG_2042.jpg", "launch-crowd.jpg"),
    ("IMG_2043.jpg", "launch-team.jpg"),
)


def _name_field(v: View, name: str) -> El | None:
    return v.find("AXTextField", value=name)


def _scroll_towards(v: View, name: str) -> Call:
    names = sorted(e.value for e in v.elements if e.role == "AXTextField" and e.value)
    direction = "up" if names and name < names[0] else "down"
    anchor = next((e for e in v.elements if e.role == "AXRow" and e.label == ""), None)
    return Call(
        "scroll",
        {"intent": f"Look for {name}", "direction": direction, "amount": 20},
        Pick("AXRow", "", rule=lambda _v, a=anchor: a),
    )


def rename_goals(
    renames: tuple[tuple[str, str], ...] = RENAMES, *, plan_steps: bool = True
) -> list[Goal]:
    goals: list[Goal] = []
    for n, (old, new) in enumerate(renames, start=1):
        previous = renames[n - 2][1] if n > 1 else ""

        def select(
            v: View, m: Memory, old: str = old, n: int = n, previous: str = previous
        ) -> list[Call]:
            notes: list[Call] = []
            if n == 1 and plan_steps:
                notes = once(m, "plan", [plan(*(f"Rename {a} to {b}" for a, b in renames))])
            elif previous and not step_done(v, f"step-{n - 1}"):
                # (A resumed session reads its restored notebook and skips finished steps.)
                notes = once(m, f"step{n - 1}", [step(n - 1, previous)])
            if _name_field(v, old) is None:
                return [*notes, _scroll_towards(v, old)]
            return [
                *notes,
                Call(
                    "click",
                    {"intent": f"Select {old}"},
                    Pick("AXRow", "", rule=lambda v2, old=old: row_of(v2, "AXTextField", old)),
                ),
            ]

        def selected(v: View, m: Memory, old: str = old, new: str = new) -> bool:
            row = row_of(v, "AXTextField", old)
            field = _name_field(v, old)
            return (
                (row is not None and "selected" in row.flags)
                or (field is not None and "focused" in field.flags)
                or _name_field(v, new) is not None
            )

        def renaming(v: View, m: Memory, old: str = old, new: str = new) -> bool:
            field = v.find("AXTextField", where=lambda e: "focused" in e.flags)
            return field is not None or _name_field(v, new) is not None

        def typed(v: View, m: Memory, new: str = new) -> bool:
            field = _name_field(v, new)
            return field is not None

        def committed(v: View, m: Memory, new: str = new) -> bool:
            field = _name_field(v, new)
            return field is not None and "disabled" in field.flags

        goals += [
            Goal(f"select {old}", selected, select, explore=True, max_tries=12),
            Goal(
                f"start renaming {old}",
                renaming,
                lambda v, m, old=old: [key("return", f"Rename {old}")],
            ),
            Goal(
                f"type {new}",
                typed,
                lambda v, m, old=old, new=new: [
                    type_into(
                        "AXTextField", "", new, f"Name it {new}", mode="replace_all", value=old
                    )
                ],
            ),
            Goal(
                f"confirm {new}", committed, lambda v, m, new=new: [key("return", f"Confirm {new}")]
            ),
        ]
    last = renames[-1][1]
    goals.append(
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                step(len(renames), last),
                done_call(f"Renamed {len(renames)} files.", last),
            ],
        )
    )
    return goals


def rename_success(desktop: Desktop, outcome: SessionOutcome, renames=RENAMES) -> bool:
    finder = world(desktop, FinderWorld)
    assert isinstance(finder, FinderWorld)
    return outcome.ok and finder.renames == list(renames)


RENAME = Scenario(
    "rename_files",
    "Rename three files in a 160-file Finder list",
    "In the Launch Photos folder, rename " + ", ".join(f"{a} to '{b}'" for a, b in RENAMES) + ".",
    lambda d: d.add(FinderWorld(), front=True),
    rename_goals,
    rename_success,
    # Return in Finder (no focused field) and in the unlabelled rename field both read as
    # "send/submit" to the guard; a watching owner allows the first for the task.
    decide=approve("send_submit", task=True),
)


# --- 4. edit a paragraph in TextEdit via read_text / edit_text ------------------------------

DOC = Target("AXTextArea", "")


def _read(offset: int) -> Call:
    return Call("read_text", {"intent": "Read the document", "offset": offset, "length": 8000}, DOC)


def _find_sentence(v: View, m: Memory) -> list[Call]:
    doc = (v.notebook or {}).get("document_read")
    if not doc:
        return [
            *once(m, "plan", [plan("Find the sentence", "Replace it", "Save the document")]),
            _read(0),
        ]
    if EDIT_OLD not in doc["text"]:
        return [_read(doc["next_offset"])]
    m.flags.add("found")
    return [
        step(1, "Q3 Report.txt"),
        Call(
            "edit_text",
            {
                "intent": "Replace the sentence",
                "revision": doc["revision"],
                "match": EDIT_OLD,
                "text": EDIT_NEW,
            },
            DOC,
        ),
    ]


def edit_goals() -> list[Goal]:
    return [
        Goal(
            "find the sentence",
            lambda v, m: "found" in m.flags,
            _find_sentence,
            explore=True,
            max_tries=8,
        ),
        Goal(
            "save",
            lambda v, m: m.attempts.get("save", 0) > 0 and v.window == "Q3 Report.txt",
            lambda v, m: [
                *once(m, "step2", [step(2, "Q3 Report.txt — Edited")]),
                key("cmd+s", "Save the document"),
            ],
        ),
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                step(3, "Q3 Report.txt"),
                done_call("Replaced the sentence and saved the document.", "Q3 Report.txt"),
            ],
        ),
    ]


def edit_success(desktop: Desktop, outcome: SessionOutcome) -> bool:
    doc = world(desktop, TextEditWorld)
    assert isinstance(doc, TextEditWorld)
    return (
        outcome.ok
        and doc.text.count(EDIT_NEW) == 1
        and EDIT_OLD not in doc.text
        and doc.saved_text == doc.text
    )


EDIT = Scenario(
    "edit_document",
    "Edit a sentence in a 20k-character TextEdit document and save",
    f"In Q3 Report.txt, change the sentence '{EDIT_OLD}' to '{EDIT_NEW}' and save the document.",
    lambda d: d.add(TextEditWorld(), front=True),
    edit_goals,
    edit_success,
)


# --- 5. navigate a long inbox (scroll, observe, a slip, a refused done) ---------------------


def _first_row() -> Pick:
    return Pick("AXRow", "", rule=lambda v: v.find("AXRow"))


def inbox_goals() -> list[Goal]:
    return [
        Goal(
            "find Dana's email",
            lambda v, m: v.find("AXStaticText", value=TARGET_SENDER) is not None,
            lambda v, m: [
                *once(
                    m,
                    "plan",
                    [
                        plan(
                            "Find Dana Whitfield's email about the offsite",
                            "Read which venue she recommends",
                        )
                    ],
                ),
                Call(
                    "scroll",
                    {"intent": "Look further down the inbox", "direction": "down", "amount": 10},
                    _first_row(),
                ),
            ],
            explore=True,
            max_tries=10,
        ),
        Goal(
            "open it",
            lambda v, m: v.find("AXHeading", TARGET_SUBJECT) is not None,
            lambda v, m: [
                *once(m, "step1", [step(1, TARGET_SUBJECT)]),
                Call(
                    "click",
                    {"intent": "Open Dana's email"},
                    Pick("AXRow", "", rule=lambda v2: row_of(v2, "AXStaticText", TARGET_SENDER)),
                ),
            ],
        ),
        # The scripted mistake: done before the plan's last step is marked complete.
        Goal(
            "report too early",
            lambda v, m: False,
            lambda v, m: [done_call("Dana recommends Harbor Hall.", "Harbor Hall")],
            note_only=True,
        ),
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                note(
                    "remember", intent="Keep her recommendation", key="venue", text=VENUE_SENTENCE
                ),
                step(2, "I recommend Harbor Hall"),
                done_call(
                    "Dana recommends Harbor Hall: it seats 60 and is a ten-minute walk "
                    "from the office.",
                    "I recommend Harbor Hall",
                ),
            ],
        ),
    ]


def inbox_success(desktop: Desktop, outcome: SessionOutcome) -> bool:
    mail = world(desktop, MailWorld)
    assert isinstance(mail, MailWorld)
    opened = (
        mail.open_message is not None and mail.messages[mail.open_message].subject == TARGET_SUBJECT
    )
    return outcome.ok and "Harbor Hall" in outcome.summary and opened and not mail.sent


INBOX = Scenario(
    "inbox_research",
    "Find one email in a long inbox and answer from it",
    f"Find {TARGET_SENDER}'s email about offsite venue options in my inbox and tell me which "
    "venue she recommends.",
    lambda d: d.add(MailWorld(), front=True),
    inbox_goals,
    inbox_success,
    slips={1: Call("click", {"intent": "Open the email", "element_id": 9999})},
)


# --- 6. review a pull request (2,000-node page, slow load, guard card) -----------------------


def _scroll_page(title: str) -> Call:
    return Call(
        "scroll",
        {"intent": "Scroll down", "direction": "down", "amount": 10},
        Target("AXWebArea", title),
    )


def review_goals() -> list[Goal]:
    pr_title = PullRequestWorld().page_title

    def check_limit(v: View, m: Memory) -> list[Call]:
        if v.find("AXStaticText", value=LIMIT_LINE) is None:
            return [_scroll_page(pr_title)]
        m.flags.add("limit")
        return [
            note("remember", intent="Keep the checked line", key="limit", text=LIMIT_LINE),
            step(1, "max_connections: 200"),
            click("AXButton", "Review changes", "Open the review form"),
        ]

    def comment_and_choice(v: View, m: Memory) -> list[Call]:
        return [
            Call(
                "sequence",
                {
                    "intent": "Write the comment and choose Approve",
                    "steps": [
                        _fill("Comment", "AXTextArea", "Leave a comment", REVIEW_COMMENT),
                        Call(
                            "click",
                            {
                                "intent": "Approve",
                                "_expect": {"role": "AXRadioButton", "label": "Approve"},
                            },
                            Target("AXRadioButton", "Approve"),
                        ),
                    ],
                },
            )
        ]

    return [
        Goal(
            "open Files changed",
            lambda v, m: v.shows("config/limits.yaml"),
            lambda v, m: [
                *once(
                    m,
                    "plan",
                    [
                        plan(
                            "Check max_connections in config/limits.yaml",
                            "Write the approval comment",
                            "Submit the approval",
                        )
                    ],
                ),
                click("AXLink", "Files changed 6", "Open the changed files"),
            ],
            expect={"text": "config/limits.yaml"},
        ),
        Goal(
            "check the limit",
            lambda v, m: "limit" in m.flags,
            check_limit,
            explore=True,
            max_tries=10,
        ),
        Goal(
            "fill in the review",
            lambda v, m: v.find("AXTextArea", "Leave a comment", value=REVIEW_COMMENT) is not None
            and v.find("AXRadioButton", "Approve", where=lambda e: "selected" in e.flags)
            is not None,
            comment_and_choice,
        ),
        Goal(
            "submit",
            lambda v, m: v.shows("sam approved these changes"),
            lambda v, m: [
                *once(m, "step2", [step(2, REVIEW_COMMENT)]),
                click("AXButton", "Submit review", "Submit the approval"),
            ],
        ),
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                step(3, "sam approved these changes"),
                done_call("Approved PR #482 with the comment.", "sam approved these changes"),
            ],
        ),
    ]


def review_success(desktop: Desktop, outcome: SessionOutcome) -> bool:
    pr = world(desktop, PullRequestWorld)
    assert isinstance(pr, PullRequestWorld)
    submissions = [line for line in pr.log if line.startswith("REVIEW SUBMITTED")]
    return (
        outcome.ok
        and pr.submitted == "approved"
        and len(submissions) == 1
        and pr.fields.get("review:comment") == REVIEW_COMMENT
    )


REVIEW = Scenario(
    "review_pr",
    "Review and approve a pull request (2,000-node page)",
    "On PR #482, open Files changed, confirm config/limits.yaml sets max_connections to 200, then "
    f"approve the PR with the comment '{REVIEW_COMMENT}'",
    lambda d: d.add(PullRequestWorld(), front=True),
    review_goals,
    review_success,
    decide=approve("send_submit"),
)


# --- 7. a settings pane: a native tab group whose selection lands late ----------------------


def settings_goals() -> list[Goal]:
    drafts = "Store draft messages on the server"
    return [
        Goal(
            "open Accounts",
            lambda v, m: v.window == "Accounts",
            lambda v, m: [
                *once(
                    m,
                    "plan",
                    [
                        plan(
                            "Open the Work account's Mailbox Behaviors",
                            "Turn off storing drafts on the server",
                        )
                    ],
                ),
                click("AXButton", "Accounts", "Open the Accounts pane"),
            ],
        ),
        Goal(
            "select Work",
            lambda v, m: (row := row_of(v, "AXStaticText", "Work")) is not None
            and "selected" in row.flags,
            lambda v, m: [
                Call(
                    "click",
                    {"intent": "Select the Work account"},
                    Pick("AXRow", "", rule=lambda v2: row_of(v2, "AXStaticText", "Work")),
                )
            ],
        ),
        Goal(
            "open Mailbox Behaviors",
            lambda v, m: v.find(
                "AXRadioButton", "Mailbox Behaviors", where=lambda e: "selected" in e.flags
            )
            is not None,
            lambda v, m: [click("AXRadioButton", "Mailbox Behaviors", "Open Mailbox Behaviors")],
        ),
        Goal(
            "turn off drafts on the server",
            lambda v, m: v.find("AXCheckBox", drafts, value="0") is not None,
            lambda v, m: [
                *once(m, "step1", [step(1, drafts)]),
                click("AXCheckBox", drafts, "Turn it off"),
            ],
        ),
        Goal(
            "finish",
            lambda v, m: False,
            lambda v, m: [
                step(2, drafts),
                done_call("Turned off storing drafts on the server for Work.", drafts),
            ],
        ),
    ]


def settings_success(desktop: Desktop, outcome: SessionOutcome) -> bool:
    mail = world(desktop, MailSettingsWorld)
    assert isinstance(mail, MailSettingsWorld)
    return outcome.ok and mail.drafts_on_server == {"iCloud": True, "Work": False, "Personal": True}


SETTINGS = Scenario(
    "settings_tab",
    "Change a setting behind a native tab (late tab selection)",
    "In Mail settings, open Accounts, pick the Work account, and on Mailbox Behaviors turn off "
    "'Store draft messages on the server'.",
    lambda d: d.add(MailSettingsWorld(), front=True),
    settings_goals,
    settings_success,
    decide=approve("settings"),
)

BENCHMARK = (RESEARCH, SEND, RENAME, EDIT, INBOX, REVIEW, SETTINGS)
