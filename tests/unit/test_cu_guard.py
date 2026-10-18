"""Tests for the deterministic live computer-use Guard (Task 3).

The Guard classifies a validated ``PlannedAction`` plus its resolved target (role, label,
app, URL, command) into a guard category, and keeps the session's owner decisions:
denied targets stay denied, "Allow for this task" covers the same category on the same
target only and is never offered for shell, purchase, credential or delete.
"""

from __future__ import annotations

import ast
import json
import sys
from pathlib import Path
from typing import Any

import pytest

from agent_host.computer_use import guard as guard_module
from agent_host.computer_use.actions import PlannedAction, validate_action
from agent_host.computer_use.guard import Guard, GuardCategory, GuardVerdict
from agent_host.computer_use.screen_state import Element, ScreenState, parse_screen_state

REPO_ROOT = Path(__file__).resolve().parents[2]
FIXTURES = REPO_ROOT / "tests" / "fixtures" / "computer_use"
PROTOCOL_DOC = REPO_ROOT / "docs" / "computer-use-live-protocol.md"


# --- builders -------------------------------------------------------------------------


def el(
    id: int,
    role: str,
    label: str,
    frame: tuple[float, float, float, float] = (100.0, 100.0, 80.0, 24.0),
    *,
    subrole: str = "",
    focused: bool = False,
    secure: bool = False,
    value: str = "",
) -> Element:
    return Element(
        id=id,
        role=role,
        subrole=subrole,
        label=label,
        value=value,
        frame=frame,
        enabled=True,
        focused=focused,
        selected=False,
        secure=secure,
        text_selection=None,
        actions=("AXPress",),
    )


def screen(
    *elements: Element,
    app: str = "Safari",
    bundle: str = "com.apple.Safari",
    url: str = "",
    title: str = "Window",
    tier: str = "ax",
) -> ScreenState:
    return ScreenState(
        screenshot_png_b64="",
        width_pt=1440,
        height_pt=900,
        scale=2.0,
        app_name=app,
        bundle_id=bundle,
        window_title=title,
        url=url,
        elements=tuple(elements),
        truncated=False,
        tier=tier,
    )


def fixture_state(name: str) -> ScreenState:
    payload = json.loads((FIXTURES / name).read_text(encoding="utf-8"))
    return parse_screen_state(payload)


def plan(name: str, args: dict[str, Any], state: ScreenState) -> PlannedAction:
    return validate_action(name, {"intent": f"test {name}", **args}, state)


def verdict_for(name: str, args: dict[str, Any], state: ScreenState) -> GuardVerdict | None:
    return Guard().check(plan(name, args, state), state)


def category_of(name: str, args: dict[str, Any], state: ScreenState) -> GuardCategory | None:
    verdict = verdict_for(name, args, state)
    return verdict.category if verdict else None


WHY = {"why_coordinates": "no element covers that spot"}


# --- vocabulary -----------------------------------------------------------------------


def test_categories_match_the_protocol_vocabulary() -> None:
    assert [c.value for c in GuardCategory] == [c.name.lower() for c in GuardCategory]
    assert {c.value for c in GuardCategory} == {
        "delete",
        "send_submit",
        "purchase",
        "shell",
        "settings",
        "discard_unsaved",
        "permission",
        "credential",
    }
    doc = PROTOCOL_DOC.read_text(encoding="utf-8")
    row = next(line for line in doc.splitlines() if line.startswith("| `guard.category`"))
    for category in GuardCategory:
        assert f"`{category.value}`" in row


# --- categories -----------------------------------------------------------------------


def test_search_box_enter_is_submit() -> None:
    state = screen(
        el(1, "AXWebArea", "Google", (0.0, 88.0, 1440.0, 812.0)),
        el(2, "AXTextField", "Search", (400.0, 300.0, 600.0, 40.0), subrole="AXSearchField",
           focused=True, value="cats"),
        url="https://www.google.com/",
        app="Google Chrome",
        bundle="com.google.Chrome",
    )
    verdict = verdict_for("key", {"combo": "return"}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert verdict.allow_for_task_permitted
    assert verdict.target_key == "send_submit|www.google.com|AXTextField|search"
    assert verdict.what and verdict.why
    assert verdict.frame == (400.0, 300.0, 600.0, 40.0)

    # Enter typed as part of the text submits too.
    assert category_of("type_text", {"element_id": 2, "text": "dogs\n"}, state) is (
        GuardCategory.SEND_SUBMIT
    )
    # Native search field, keypad enter, cmd+return.
    native = screen(el(3, "AXSearchField", "Search", focused=True), app="Mail",
                    bundle="com.apple.mail")
    assert category_of("key", {"combo": "enter"}, native) is GuardCategory.SEND_SUBMIT
    notes = screen(el(4, "AXTextArea", "Body", focused=True), app="Mail", bundle="com.apple.mail")
    assert category_of("key", {"combo": "cmd+return"}, notes) is GuardCategory.SEND_SUBMIT
    # A plain newline in a native multi-line text area is just a newline.
    assert category_of("key", {"combo": "return"}, notes) is None
    assert category_of("type_text", {"element_id": 4, "text": "line\nline"}, notes) is None
    # Enter with nothing focused: unknown receiver, err toward guarding.
    assert category_of("key", {"combo": "return"}, screen(el(5, "AXButton", "x"))) is (
        GuardCategory.SEND_SUBMIT
    )


def test_submit_buttons_on_the_signin_fixture() -> None:
    state = fixture_state("screen_state_chrome_truncated.json")
    verdict = verdict_for("click", {"element_id": 6}, state)  # "Next"
    assert verdict is not None
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert verdict.target_key == "send_submit|accounts.example.com|AXButton|next"
    assert '"Next"' in verdict.what
    for label in ("Submit", "Send", "Post", "Publish", "Search", "Go", "Log in", "Login",
                  "Sign in", "Signin", "Next", "Continue", "Save", "Apply", "Confirm",
                  "Reply all", "Tweet", "Sign up", "Register"):
        native = screen(el(9, "AXButton", label))
        assert category_of("click", {"element_id": 9}, native) is GuardCategory.SEND_SUBMIT, label
    # Word match, not substring.
    for label in ("Posts", "Gopher", "Saved items", "Nextcloud", "Logging"):
        assert category_of("click", {"element_id": 9}, screen(el(9, "AXButton", label))) is None


def test_typing_into_secure_field_is_credential_guard() -> None:
    state = fixture_state("screen_state_chrome_truncated.json")
    verdict = verdict_for("type_text", {"element_id": 3, "text": "hunter2"}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.CREDENTIAL
    assert not verdict.allow_for_task_permitted
    assert "hunter2" not in verdict.what and "hunter2" not in verdict.why
    assert "hunter2" not in verdict.target_key
    assert verdict.target_key == "credential|accounts.example.com|AXTextField|password"

    # Credential-looking labels count even when the field is not marked secure.
    for label in ("Password", "Passcode", "Card number", "CVV", "CVC", "SSN",
                  "Social Security number", "PIN", "Security code"):
        state = screen(el(9, "AXTextField", label))
        assert category_of("type_text", {"element_id": 9, "text": "1234"}, state) is (
            GuardCategory.CREDENTIAL
        ), label
    # The secure subrole alone is enough.
    sub = screen(el(9, "AXTextField", "Field", subrole="AXSecureTextField", secure=True))
    assert category_of("type_text", {"element_id": 9, "text": "x"}, sub) is (
        GuardCategory.CREDENTIAL
    )
    # Ordinary fields are not credentials.
    email = fixture_state("screen_state_chrome_truncated.json")
    assert category_of("type_text", {"element_id": 2, "text": "alex@example.com"}, email) is None


def test_typing_with_no_target_into_focused_secure_field_is_credential() -> None:
    state = screen(
        el(1, "AXTextField", "Email", (520.0, 300.0, 400.0, 48.0)),
        el(2, "AXTextField", "Account", (520.0, 372.0, 400.0, 48.0),
           subrole="AXSecureTextField", secure=True, focused=True),
        url="https://accounts.example.com/signin",
    )
    verdict = verdict_for("type_text", {"text": "hunter2"}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.CREDENTIAL
    assert not verdict.allow_for_task_permitted
    assert verdict.frame == (520.0, 372.0, 400.0, 48.0)

    # Focus on an ordinary field: not a credential.
    plain = screen(el(1, "AXTextField", "Email", focused=True))
    assert category_of("type_text", {"text": "alex@example.com"}, plain) is None


def test_typing_at_coordinates_over_secure_field_is_credential() -> None:
    state = screen(
        el(1, "AXWebArea", "Sign in", (0.0, 88.0, 1440.0, 812.0)),
        el(2, "AXGroup", "Form", (500.0, 280.0, 440.0, 200.0)),
        el(3, "AXTextField", "Account", (520.0, 372.0, 400.0, 48.0),
           subrole="AXSecureTextField", secure=True),
        url="https://accounts.example.com/signin",
    )
    # The smallest element containing the point is the secure field.
    verdict = verdict_for("type_text", {"x": 600, "y": 390, "text": "hunter2", **WHY}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.CREDENTIAL
    assert verdict.target_key == "credential|accounts.example.com|AXTextField|account"


def test_typing_with_undeterminable_target_is_credential() -> None:
    # No element under the point.
    state = screen(el(1, "AXTextField", "Email", (520.0, 300.0, 400.0, 48.0)))
    verdict = verdict_for("type_text", {"x": 50, "y": 800, "text": "x", **WHY}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.CREDENTIAL
    assert not verdict.allow_for_task_permitted
    # No target and nothing focused.
    assert category_of("type_text", {"text": "x"}, state) is GuardCategory.CREDENTIAL
    # Only a container under the point: the field that will get the text is unknown.
    web = screen(el(1, "AXWebArea", "Page", (0.0, 88.0, 1440.0, 812.0)), url="https://a.example/")
    assert category_of("type_text", {"x": 600, "y": 390, "text": "x", **WHY}, web) is (
        GuardCategory.CREDENTIAL
    )
    # Canvas tier: no element map at all.
    canvas = screen(tier="canvas")
    assert category_of("type_text", {"x": 600, "y": 390, "text": "x", **WHY}, canvas) is (
        GuardCategory.CREDENTIAL
    )
    # A text field under the point is determinable (and not a credential).
    assert category_of("type_text", {"x": 600, "y": 310, "text": "x", **WHY}, state) is None


def test_run_shell_never_task_allowable() -> None:
    state = screen()
    verdict = verdict_for("run_shell", {"command": "ls -la ~/Desktop"}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.SHELL
    assert not verdict.allow_for_task_permitted
    assert "ls -la ~/Desktop" in verdict.what  # the owner sees the exact command
    assert verdict.buttons == ("deny", "show_first", "once")

    guard = Guard()
    with pytest.raises(ValueError):
        guard.record(verdict, "task")
    guard.record(verdict, "once")
    assert not guard.is_preallowed(verdict)  # once never carries over
    assert not guard.is_denied(verdict)

    for category in (GuardCategory.SHELL, GuardCategory.PURCHASE, GuardCategory.CREDENTIAL,
                     GuardCategory.DELETE):
        assert not GuardVerdict.permits_task(category)
    for category in (GuardCategory.SEND_SUBMIT, GuardCategory.SETTINGS,
                     GuardCategory.DISCARD_UNSAVED, GuardCategory.PERMISSION):
        assert GuardVerdict.permits_task(category)


def test_shell_in_a_terminal_app_is_shell() -> None:
    # Typing a command into Terminal and pressing Return must not dodge the run_shell guard.
    term = screen(el(1, "AXTextArea", "shell", focused=True), app="Terminal",
                  bundle="com.apple.Terminal")
    assert category_of("key", {"combo": "return"}, term) is GuardCategory.SHELL
    assert category_of("type_text", {"element_id": 1, "text": "rm -rf ~/x\n"}, term) is (
        GuardCategory.SHELL
    )
    assert category_of("type_text", {"element_id": 1, "text": "rm -rf ~/x"}, term) is None
    iterm = screen(el(1, "AXTextArea", "", focused=True), app="iTerm2",
                   bundle="com.googlecode.iterm2")
    assert category_of("key", {"combo": "enter"}, iterm) is GuardCategory.SHELL


def test_delete_discard_purchase_settings_permission() -> None:
    cases = {
        "Delete": GuardCategory.DELETE,
        "Remove from list": GuardCategory.DELETE,
        "Move to Trash": GuardCategory.DELETE,
        "Erase": GuardCategory.DELETE,
        "Uninstall": GuardCategory.DELETE,
        "Discard": GuardCategory.DISCARD_UNSAVED,
        "Don't Save": GuardCategory.DISCARD_UNSAVED,
        "Don’t Save": GuardCategory.DISCARD_UNSAVED,
        "Revert": GuardCategory.DISCARD_UNSAVED,
        "Buy now": GuardCategory.PURCHASE,
        "Pay": GuardCategory.PURCHASE,
        "Place your order": GuardCategory.PURCHASE,
        "Checkout": GuardCategory.PURCHASE,
        "Subscribe": GuardCategory.PURCHASE,
        "Allow": GuardCategory.PERMISSION,
        "Always Allow": GuardCategory.PERMISSION,
        "Grant access": GuardCategory.PERMISSION,
    }
    for label, expected in cases.items():
        state = screen(el(9, "AXButton", label))
        assert category_of("click", {"element_id": 9}, state) is expected, label
        assert category_of("double_click", {"element_id": 9}, state) is expected, label
    # Menu items count as well.
    menu = screen(el(9, "AXMenuItem", "Delete Note"), app="Notes", bundle="com.apple.Notes")
    assert category_of("click", {"element_id": 9}, menu) is GuardCategory.DELETE
    # The most restrictive category wins ("Save" is submit, "Don't Save" discards).
    both = screen(el(9, "AXButton", "Pay and send"))
    assert category_of("click", {"element_id": 9}, both) is GuardCategory.PURCHASE
    # cmd+delete trashes the selection in Finder.
    finder = screen(el(1, "AXList", "Files", focused=True), app="Finder", bundle="com.apple.finder")
    assert category_of("key", {"combo": "cmd+delete"}, finder) is GuardCategory.DELETE
    assert category_of("key", {"combo": "cmd+backspace"}, finder) is GuardCategory.DELETE
    # Dragging onto the Trash deletes.
    dock = screen(el(1, "AXCell", "Report.pdf", (100.0, 100.0, 60.0, 60.0)),
                  el(2, "AXDockItem", "Trash", (1300.0, 850.0, 50.0, 50.0)),
                  app="Finder", bundle="com.apple.finder")
    assert category_of("drag", {"element_id": 1, "to_element_id": 2}, dock) is (
        GuardCategory.DELETE
    )

    # Settings: any interaction in System Settings, and opening it.
    for bundle in ("com.apple.systempreferences", "com.apple.Settings"):
        settings = screen(el(9, "AXCheckBox", "Wi-Fi"), app="System Settings", bundle=bundle)
        verdict = verdict_for("click", {"element_id": 9}, settings)
        assert verdict is not None and verdict.category is GuardCategory.SETTINGS, bundle
        assert verdict.allow_for_task_permitted
    for app in ("System Settings", "System Preferences", "system settings"):
        assert category_of("open_app", {"name": app}, screen()) is GuardCategory.SETTINGS, app


def test_destructive_dialog_button_errs_toward_delete() -> None:
    state = screen(
        el(1, "AXSheet", "", (500.0, 300.0, 400.0, 200.0)),
        el(2, "AXStaticText", "This item will be deleted immediately. You can't undo this.",
           (520.0, 320.0, 360.0, 40.0)),
        el(3, "AXButton", "OK", (800.0, 450.0, 80.0, 30.0)),
        el(4, "AXButton", "Cancel", (700.0, 450.0, 80.0, 30.0)),
        app="Finder",
        bundle="com.apple.finder",
    )
    assert category_of("click", {"element_id": 3}, state) is GuardCategory.DELETE
    assert category_of("click", {"element_id": 4}, state) is None  # backing out is safe
    # A dialog without destructive text does not turn "OK" into a delete.
    calm = screen(
        el(1, "AXWindow", "Info", (500.0, 300.0, 400.0, 200.0), subrole="AXDialog"),
        el(2, "AXStaticText", "Export finished.", (520.0, 320.0, 360.0, 40.0)),
        el(3, "AXButton", "OK", (800.0, 450.0, 80.0, 30.0)),
    )
    assert category_of("click", {"element_id": 3}, calm) is None


def test_plain_navigation_click_is_not_guarded() -> None:
    textedit = fixture_state("screen_state_textedit.json")
    assert category_of("click", {"element_id": 9}, textedit) is None  # File menu
    assert category_of("click", {"element_id": 6}, textedit) is None  # Align Left
    assert category_of("click", {"element_id": 7}, textedit) is None  # the text area
    assert category_of("right_click", {"element_id": 8}, textedit) is None
    assert category_of("type_text", {"element_id": 7, "text": "Dentist 3pm"}, textedit) is None
    assert category_of("select_text", {"element_id": 7, "match": "Buy milk"}, textedit) is None
    assert category_of("scroll", {"element_id": 7, "direction": "down"}, textedit) is None
    assert category_of("key", {"combo": "cmd+b"}, textedit) is None
    assert category_of("navigate", {"url": "https://example.com/"}, textedit) is None
    assert category_of("open_app", {"name": "Notes"}, textedit) is None
    assert category_of("focus_window", {"name": "Notes"}, textedit) is None
    assert category_of("wait", {"ms": 500}, textedit) is None
    assert category_of("ask_user", {"question": "Which one?"}, textedit) is None
    signin = fixture_state("screen_state_chrome_truncated.json")
    assert category_of("click", {"element_id": 5}, signin) is None  # "Forgot password?" link
    assert category_of("click", {"element_id": 3}, signin) is None  # focusing the field
    # Clicking into a search field focuses it; it does not submit.
    search = screen(el(9, "AXSearchField", "Search"))
    assert category_of("click", {"element_id": 9}, search) is None
    assert category_of("click", {"x": 10, "y": 10, **WHY}, search) is None


def test_edge_rules() -> None:
    # Declining a permission is not a grant.
    for label in ("Don't Allow", "Don\u2019t Allow", "Not Now", "Deny"):
        assert category_of("click", {"element_id": 9}, screen(el(9, "AXButton", label))) is None
    # Keychain / password prompts: everything there is credential entry (allow once only).
    keychain = screen(el(9, "AXButton", "Always Allow"), app="SecurityAgent",
                      bundle="com.apple.SecurityAgent")
    verdict = verdict_for("click", {"element_id": 9}, keychain)
    assert verdict is not None and verdict.category is GuardCategory.CREDENTIAL
    assert not verdict.allow_for_task_permitted
    # Space activates the focused button.
    focused = screen(el(9, "AXButton", "Delete", focused=True))
    assert category_of("key", {"combo": "space"}, focused) is GuardCategory.DELETE
    # A coordinate click in System Settings is a settings change.
    settings = screen(app="System Settings", bundle="com.apple.systempreferences")
    verdict = verdict_for("click", {"x": 300, "y": 200, **WHY}, settings)
    assert verdict is not None and verdict.category is GuardCategory.SETTINGS
    assert verdict.what == "Click at (300, 200) in System Settings"
    assert verdict.frame == (300.0, 200.0, 0.0, 0.0)
    assert verdict.target_key == "settings|com.apple.systempreferences|point|300,200"
    # Untrusted labels are shortened and kept on one line in the card text.
    long = screen(el(9, "AXButton", "Delete\n" + "x" * 500))
    verdict = verdict_for("click", {"element_id": 9}, long)
    assert verdict is not None and "\n" not in verdict.what and len(verdict.what) < 120
    # A malformed URL just loses its host scope.
    odd = screen(el(9, "AXButton", "Send"), url="http://[::1")
    verdict = verdict_for("click", {"element_id": 9}, odd)
    assert verdict is not None and verdict.target_key == "send_submit|com.apple.Safari|AXButton|send"


# --- scope rules ----------------------------------------------------------------------


def test_allow_for_task_covers_same_target_only() -> None:
    state = screen(
        el(1, "AXSearchField", "Search", (400.0, 100.0, 300.0, 30.0), focused=True),
        el(2, "AXButton", "Send", (800.0, 100.0, 60.0, 30.0)),
        el(3, "AXButton", "Save", (900.0, 100.0, 60.0, 30.0)),
        app="Mail",
        bundle="com.apple.mail",
    )
    guard = Guard()
    enter = guard.check(plan("key", {"combo": "return"}, state), state)
    assert enter is not None and enter.category is GuardCategory.SEND_SUBMIT
    assert not guard.is_preallowed(enter)
    guard.record(enter, "task")

    # The same search box again (even re-perceived with a new id and frame) is covered.
    again_state = screen(
        el(7, "AXSearchField", "SEARCH", (410.0, 120.0, 300.0, 30.0), focused=True),
        app="Mail",
        bundle="com.apple.mail",
    )
    again = guard.check(plan("key", {"combo": "return"}, again_state), again_state)
    assert again is not None and guard.is_preallowed(again)

    # A different target, the same target in another app, or another category is not.
    send = guard.check(plan("click", {"element_id": 2}, state), state)
    save = guard.check(plan("click", {"element_id": 3}, state), state)
    assert send is not None and not guard.is_preallowed(send)
    assert save is not None and not guard.is_preallowed(save)
    other_app = screen(el(1, "AXSearchField", "Search", focused=True), app="Notes",
                       bundle="com.apple.Notes")
    elsewhere = guard.check(plan("key", {"combo": "return"}, other_app), other_app)
    assert elsewhere is not None and not guard.is_preallowed(elsewhere)

    # Web forms are scoped by host.
    web_a = screen(el(1, "AXTextField", "Search", focused=True), url="https://a.example/x")
    web_a2 = screen(el(4, "AXTextField", "Search", focused=True), url="https://a.example/y?q=1")
    web_b = screen(el(1, "AXTextField", "Search", focused=True), url="https://b.example/x")
    first = guard.check(plan("key", {"combo": "return"}, web_a), web_a)
    assert first is not None
    guard.record(first, "task")
    same_host = guard.check(plan("key", {"combo": "return"}, web_a2), web_a2)
    other_host = guard.check(plan("key", {"combo": "return"}, web_b), web_b)
    assert same_host is not None and guard.is_preallowed(same_host)
    assert other_host is not None and not guard.is_preallowed(other_host)

    # "Allow for this task" is refused where it is not offered, and "once" never sticks.
    trash = screen(el(5, "AXButton", "Delete"))
    delete = guard.check(plan("click", {"element_id": 5}, trash), trash)
    assert delete is not None and not delete.allow_for_task_permitted
    with pytest.raises(ValueError):
        guard.record(delete, "task")
    guard.record(delete, "once")
    assert not guard.is_preallowed(delete)
    with pytest.raises(ValueError):
        guard.record(delete, "maybe")  # type: ignore[arg-type]


def test_denied_target_stays_denied() -> None:
    state = fixture_state("screen_state_chrome_truncated.json")
    guard = Guard()
    verdict = guard.check(plan("click", {"element_id": 6}, state), state)
    assert verdict is not None
    assert not guard.is_denied(verdict)
    guard.record(verdict, "deny")
    assert guard.is_denied(verdict)

    # Re-proposed after a re-perceive (new id, moved frame), or as a key press with the
    # button focused: same category + same target, still denied.
    moved = screen(
        el(11, "AXButton", "next", (850.0, 540.0, 80.0, 40.0)),
        url="https://accounts.example.com/other-page",
        app="Google Chrome",
        bundle="com.google.Chrome",
    )
    again = guard.check(plan("double_click", {"element_id": 11}, moved), moved)
    assert again is not None and guard.is_denied(again)

    # A timeout counts as a denial.
    shell = guard.check(plan("run_shell", {"command": "rm -rf ~/tmp/x"}, state), state)
    assert shell is not None
    guard.record(shell, "timeout")
    assert guard.is_denied(shell)
    other = guard.check(plan("run_shell", {"command": "ls"}, state), state)
    assert other is not None and not guard.is_denied(other)

    # A later explicit owner allowance for the task lifts a denial (latest decision wins),
    # and a denial withdraws an earlier task allowance.
    guard.record(verdict, "task")
    assert not guard.is_denied(verdict) and guard.is_preallowed(verdict)
    guard.record(verdict, "deny")
    assert guard.is_denied(verdict) and not guard.is_preallowed(verdict)


# --- ring rule ------------------------------------------------------------------------


def test_guard_module_imports_only_stdlib_and_cu_modules() -> None:
    tree = ast.parse(Path(guard_module.__file__).read_text(encoding="utf-8"))
    imported: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            imported.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            imported.add(node.module)
    local = {name for name in imported if name.startswith("agent_host")}
    assert local <= {
        "agent_host.computer_use.actions",
        "agent_host.computer_use.screen_state",
    }
    roots = {name.split(".")[0] for name in imported - local}
    assert roots <= set(sys.stdlib_module_names), roots - set(sys.stdlib_module_names)
