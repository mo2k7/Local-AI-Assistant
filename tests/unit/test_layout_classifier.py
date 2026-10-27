"""Session 3: rules that pick a run's layout intent from its task and tools."""

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.workspace_layout import LayoutIntent
from agent_host.core.workspace.classifier import (
    Signal, classify, intent_of_tool, signals_from_task, signals_from_tool,
)


def test_classifier_rules_pick_code_for_diff_heavy_runs():
    sigs = (signals_from_tool("shell", "Ran git diff --stat")
            + signals_from_tool("shell", "Ran pytest -q")
            + signals_from_tool("files", "Read src/app.py"))
    assert classify(sigs) is LayoutIntent.CODE


def test_computer_tools_win_outright():
    assert classify(signals_from_tool("computer_use", "Clicked Save")) is LayoutIntent.COMPUTER
    assert classify(signals_from_tool("read_screen", "Read the window")) is LayoutIntent.COMPUTER


def test_web_and_documents():
    assert classify(signals_from_tool("browse_web", "Searched M4 prices")) is LayoutIntent.RESEARCH
    assert classify(signals_from_tool("read_document", "Read lease.pdf")) is LayoutIntent.DOCUMENT
    assert classify(signals_from_tool("files", "Read Q3 report.docx")) is LayoutIntent.DOCUMENT


def test_data_from_files_and_shell():
    assert classify(signals_from_tool("files", "Read sales.csv")) is LayoutIntent.DATA
    assert classify(signals_from_tool("shell", "Ran duckdb -c 'select 1'")) is LayoutIntent.DATA


def test_plain_shell_is_weak_code():
    assert signals_from_tool("shell", "Ran ls -la") == (Signal(LayoutIntent.CODE, 1),)
    assert classify(signals_from_tool("shell", "Ran ls -la")) is None


def test_inconclusive_returns_none():
    assert classify(()) is None
    assert classify((Signal(LayoutIntent.CODE, 2), Signal(LayoutIntent.RESEARCH, 2))) is None
    assert classify((Signal(LayoutIntent.DOCUMENT, 1),)) is None


def test_task_keywords_alone_can_decide():
    assert classify(signals_from_task("Plot the CSV averages", ExecutionMode.DIRECT)) \
        is LayoutIntent.DATA
    assert classify(signals_from_task("Fix the failing build test", ExecutionMode.DIRECT)) \
        is LayoutIntent.CODE
    assert classify(signals_from_task("Hello there", ExecutionMode.DIRECT)) is None


def test_task_keywords_match_whole_words_case_insensitively():
    assert signals_from_task("CODE review", ExecutionMode.DIRECT) == (
        Signal(LayoutIntent.CODE, 1),)
    assert signals_from_task("decode this", ExecutionMode.DIRECT) == ()
    assert classify(signals_from_task("Open the app and click Fill in", ExecutionMode.DIRECT)) \
        is LayoutIntent.COMPUTER


def test_unknown_tool_has_no_signal():
    assert signals_from_tool("weather", "Looked up the weather") == ()


def test_intent_of_tool_needs_a_strong_signal():
    assert intent_of_tool("browse_web", "Fetched a page") is LayoutIntent.RESEARCH
    assert intent_of_tool("shell", "Ran ls") is None
    assert intent_of_tool("notes", "Saved a note") is None


@pytest.mark.parametrize("summary", ["apk add ripgrep", "pip install pandas", "npm install",
                                     "brew install jq", "cargo install ripgrep",
                                     "pip3 install -r requirements.txt"])
def test_install_commands_vote_code(summary):
    assert signals_from_tool("shell", summary) == (Signal(LayoutIntent.CODE, 2),)


@pytest.mark.parametrize("summary, intent", [
    ("mac open -a Safari", LayoutIntent.COMPUTER),
    ("mac screencapture -x shot.png", LayoutIntent.COMPUTER),
    ("mac xcodebuild -scheme App", LayoutIntent.CODE),
    ("mac defaults read com.apple.dock", LayoutIntent.CODE),
])
def test_mac_open_votes_computer_else_code(summary, intent):
    assert signals_from_tool("shell", summary) == (Signal(intent, 2),)
    assert intent_of_tool("shell", summary) is intent


def test_skill_mode_votes_at_start():
    assert Signal(LayoutIntent.CODE, 1) in signals_from_task("Hello", ExecutionMode.DIRECT,
                                                             skill_mode="code")
    assert Signal(LayoutIntent.RESEARCH, 1) in signals_from_task("Hello", ExecutionMode.DIRECT,
                                                                 skill_mode="research")
    assert signals_from_task("Hello", ExecutionMode.DIRECT, skill_mode="assistant") == ()


def test_skill_tool_alone_never_flips_the_layout():
    assert signals_from_tool("skill", "Loaded skill: pdf-tools") == ()
