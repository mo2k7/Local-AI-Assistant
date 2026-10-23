"""Ruling 85d: the background-job check may over-refuse but never misses a real job.

``leaves_background_processes`` reads a command the way the app's /bin/bash (3.2) does:

* ``$((…))``, ``((…))`` and ``$[…]`` are arithmetic, so a ``<<`` inside them is a shift, not
  a here-document (R1);
* ``$(…)``, backticks and ``<(…)`` are commands of their own, also inside double quotes and
  here-document bodies that expand;
* when the text can't be read that way (an unterminated quote, say) a raw scan decides, and
  any ``&`` outside ``&&``, ``&>``, ``>&``, ``<&`` and ``|&``, or any nohup/setsid/disown,
  counts as job control (R2);
* ``wait`` excuses a job only when it is a top-level ``wait`` command, run unconditionally
  later in the same list (the same line, as bash parses it) with nothing in between that can
  end the list early.
"""

from __future__ import annotations

import pytest

from agent_host.adapters.tools.shell.command_parts import leaves_background_processes

#: R1: arithmetic << is a shift; it must not hide a later & behind a phantom here-document.
ARITHMETIC_SHIFT = [
    "echo $((1<<2))\nsleep 9 &",
    "(( 1 << 2 ))\nsleep 9 &",
    "echo $[1<<2]\ntrue && sleep 9 &",
    "echo \"$((1<<2))\"\nsleep 9 &",
    "if ((1<<2)); then :; fi\nsleep 9 &",
    "for ((i=1<<2; i<5; i++)); do :; done\nsleep 9 &",
    "echo ${x:-1<<2}\nsleep 9 &",
    "echo $((1<<2))\n2\nsleep 9 &",
]

#: R2: text the lexer couldn't read used to mean "no job".
UNREADABLE_BUT_BACKGROUNDING = [
    "x=\"$(echo \"it's\")\"; sleep 9 &",
    "echo \"$(printf %s \"it's\")\" ; sleep 9 &",
    "echo \"$(echo '\"')\" ; sleep 9 &",
    "sleep 9 &\necho 'abc",
    "sleep 9 &\necho \"abc",
    "sleep 9 &\necho $(echo",
    "nohup ./serve\necho 'abc",
]

#: Jobs hidden inside substitutions still count (they outlive the command too).
SUBSTITUTED_JOBS = [
    "x=\"$(sleep 9 > /dev/null &)\"",
    "echo `sleep 9 > /dev/null &`",
    "cat <<EOF\n$(sleep 9 > /dev/null &)\nEOF",
    "echo ${x:-$(sleep 9 > /dev/null &)}",
    "echo $(( $(sleep 9 > /dev/null &) + 1 ))",
    "cat <(sleep 9 > /dev/null &)",
]

#: Ruling 85d: wait counts only as a top-level, unconditional wait later in the same list.
NARROWED_WAIT = [
    "sleep 9 & false && wait",
    "sleep 9 & echo x || wait",
    "sleep 9 & wait echo",
    "sleep 9 & wait %1",
    "sleep 9 &\nwait",
    "sleep 9 & wait | cat",
    "sleep 9 & wait &",
    "(sleep 9 &); wait",
    "( sleep 9 & ) ; wait",
    "sleep 9 & ( wait )",
    "sleep 9 & if true; then wait; fi",
    "sleep 9 & disown; wait",
    "{ sleep 9 & } & wait",
    "{ sleep 9 & } && true & wait",
    "{ sleep 9 & } && { true; } & wait",
    "sleep 9 & wait > $((1/0))",
    "true | { sleep 9 & } ; wait",
    "true | while true; do sleep 9 & break; done; wait",
    "f() { sleep 9 & }; f; wait",
    "sleep 9 & exit; wait",
    "sleep 9 & exec true; wait",
    "sleep 9 & echo ${x:?unset}; wait",
    "sleep 9 & echo $((1/0)); wait",
    "sleep 9 & UID=3; wait",
    "set -e\nsleep 9 & false; wait",
    "readonly r=1\nsleep 9 & r=2; wait",
    "sleep 9 & echo \"$(echo # )\"; wait",
    "sleep 9 & cat <<EOF; wait\n${x:?}\nEOF",
    "sleep 9 & kill $$; wait",
    "for f in a b; do sleep 9 & [ $f = b ] && exit; done; wait",
    "sleep 9 & echo a ;; wait",
    "sleep 9 &\necho a &; wait",
]

#: Ordinary commands that must still get an ordinary card.
NOT_BACKGROUNDING = [
    # The fix round 2 (I1) cases.
    "cat > notes.md <<'EOF'\nTom & Jerry\nEOF",
    "cat > a.html <<EOF\n<p>R&D &amp; more</p>\nEOF",
    "echo hi # a &amp; b",
    "# &amp; a comment\nls",
    "python3 -c 'print(5 & 3)'",
    "a & b; wait",
    # Arithmetic and substitutions read as bash reads them.
    "echo $((1<<2))\necho done",
    "echo $((5 & 3))",
    "(( x = 5 & 3 ))",
    "echo $[5 & 3]",
    "echo \"$(echo \"a & b\")\"",
    "x=\"$(echo \"it's\")\"; echo \"$x\"",
    "git commit -m \"$(cat <<'EOF'\nfeat: R&D notes\n\nCo-Authored-By: someone\nEOF\n)\"",
    "git commit -m \"$(cat <<'EOF'\nFix #12: R&D\nEOF\n)\"",
    "x=$(a & b; wait)",
    "echo ${x:-'a & b'}",
    "cat <<EOF\nTom & Jerry $(date)\nEOF",
    # The narrowed wait still allows the everyday forms.
    "sleep 1 & sleep 2 & wait",
    "make a & make b; wait",
    "make a & make b; wait && echo done",
    "for f in a b; do convert \"$f\" & done; wait",
    "for f in a b\ndo\n  convert \"$f\" &\ndone; wait",
    "while read -r f; do gzip \"$f\" & done < list.txt; wait",
    "cd build && make a & make b; wait",
    "a & b & wait 2>/dev/null",
]


@pytest.mark.parametrize("command", ARITHMETIC_SHIFT)
def test_arithmetic_shift_never_opens_a_here_document(command) -> None:
    assert leaves_background_processes(command), command


@pytest.mark.parametrize("command", UNREADABLE_BUT_BACKGROUNDING)
def test_unreadable_text_falls_back_to_a_conservative_scan(command) -> None:
    assert leaves_background_processes(command), command


@pytest.mark.parametrize("command", SUBSTITUTED_JOBS)
def test_jobs_inside_substitutions_are_found(command) -> None:
    assert leaves_background_processes(command), command


@pytest.mark.parametrize("command", NARROWED_WAIT)
def test_wait_only_excuses_a_job_it_surely_waits_for(command) -> None:
    assert leaves_background_processes(command), command


@pytest.mark.parametrize("command", NOT_BACKGROUNDING)
def test_ordinary_commands_are_not_job_control(command) -> None:
    assert not leaves_background_processes(command), command


@pytest.mark.parametrize("command", [
    "echo 'a & b",          # an & in an unterminated quote: over-refused, never missed
    "echo \"x\" 'y && z & ",
    "echo 'nohup",
])
def test_the_fallback_only_over_refuses(command) -> None:
    assert leaves_background_processes(command), command


@pytest.mark.parametrize("command", [
    "echo 'a && b",
    "echo 'cmd &> log",
    "echo 'cmd 2>&1",
    "echo 'cmd <&0",
    "echo 'cmd |& tee",
])
def test_the_fallback_ignores_ampersands_that_are_not_job_control(command) -> None:
    assert not leaves_background_processes(command), command


def test_deep_nesting_does_not_crash() -> None:
    deep = "$(" * 2000 + "sleep 9 &" + ")" * 2000
    assert leaves_background_processes(deep)
    assert leaves_background_processes("echo " + "\"$(" * 400 + "x" + ")\"" * 400 + "; sleep 9 &")
