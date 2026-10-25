"""A default-encrypted audit must never replace a locked or concurrently created master key.

Every security-tool call is fake. No test invokes security or the production Keychain.
"""

import base64
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor

import pytest

from agent_host.memory import keychain

REAL_LOAD = keychain._load_from_keychain
REAL_RUN = keychain._run_security
FIXTURE = b"f" * 32
NOT_FOUND = (-25300) & 255
DUPLICATE = (-25299) & 255


@pytest.fixture(autouse=True)
def fake_security(monkeypatch):
    monkeypatch.setattr(keychain, "_security_available", lambda: True)
    monkeypatch.setattr(keychain, "_load_from_keychain", REAL_LOAD)

    def forbidden(_args):
        raise AssertionError("Test must configure a fake security-tool reply")

    monkeypatch.setattr(keychain, "_run_security", forbidden)


def reply(code=0, stdout="", stderr=""):
    return subprocess.CompletedProcess(["fixture-security"], code, stdout, stderr)


@pytest.mark.parametrize("code", [1, 36, 51, 128, -9])
def test_read_failure_never_becomes_missing_and_never_adds_or_replaces_key(monkeypatch, code):
    calls = []

    def run(args):
        calls.append(args)
        return reply(code, stderr="PRIVATE_FIXTURE_DIAGNOSTIC")

    monkeypatch.setattr(keychain, "_run_security", run)
    with pytest.raises(keychain.KeychainError) as caught:
        keychain.get_or_create_master_key()
    assert [args[0] for args in calls] == ["find-generic-password"]
    assert "PRIVATE_FIXTURE_DIAGNOSTIC" not in str(caught.value)


def test_empty_successful_lookup_is_not_missing(monkeypatch):
    calls = []

    def run(args):
        calls.append(args)
        return reply(stdout="")

    monkeypatch.setattr(keychain, "_run_security", run)
    with pytest.raises(keychain.KeychainError):
        keychain.get_or_create_master_key()
    assert [args[0] for args in calls] == ["find-generic-password"]


def test_only_item_not_found_allows_exclusive_creation(monkeypatch):
    calls = []

    def run(args):
        calls.append(args)
        return reply(NOT_FOUND) if args[0] == "find-generic-password" else reply()

    monkeypatch.setattr(keychain, "_run_security", run)
    material = keychain.get_or_create_master_key()
    assert len(material.raw) == 32
    assert [args[0] for args in calls] == ["find-generic-password", "add-generic-password"]
    assert "-U" not in calls[1]  # Update can destroy every existing encrypted store.


def test_creation_error_does_not_expose_raw_tool_output(monkeypatch):
    def run(args):
        return (reply(NOT_FOUND) if args[0] == "find-generic-password"
                else reply(36, stderr="PRIVATE_FIXTURE_KEY_AND_DETAIL"))

    monkeypatch.setattr(keychain, "_run_security", run)
    with pytest.raises(keychain.KeychainError) as caught:
        keychain.get_or_create_master_key()
    assert "PRIVATE_FIXTURE_KEY_AND_DETAIL" not in str(caught.value)


def test_concurrent_first_use_returns_one_stable_key_without_replacement(monkeypatch):
    lock, first_reads = threading.Lock(), threading.Barrier(2)
    current = None
    reads = 0
    calls = []

    def run(args):
        nonlocal current, reads
        with lock:
            calls.append(args)
        if args[0] == "find-generic-password":
            with lock:
                reads += 1
                initial = reads <= 2
                snapshot = current
            if initial:
                first_reads.wait(timeout=2)
                return reply(NOT_FOUND)
            assert snapshot is not None
            return reply(stdout=snapshot)
        assert args[0] == "add-generic-password"
        value = args[args.index("-w") + 1]
        with lock:
            if current is not None and "-U" not in args:
                return reply(DUPLICATE)
            current = value
        return reply()

    monkeypatch.setattr(keychain, "_run_security", run)
    with ThreadPoolExecutor(max_workers=2) as pool:
        first = pool.submit(keychain.get_or_create_master_key)
        second = pool.submit(keychain.get_or_create_master_key)
        keys = [first.result(timeout=4).raw, second.result(timeout=4).raw]
    assert keys[0] == keys[1]
    assert current == base64.b64encode(keys[0]).decode("ascii")
    assert all("-U" not in args for args in calls)


def test_duplicate_followed_by_failed_read_refuses_ephemeral_generated_key(monkeypatch):
    results = iter([reply(NOT_FOUND), reply(DUPLICATE), reply(36)])
    monkeypatch.setattr(keychain, "_run_security", lambda _args: next(results))
    with pytest.raises(keychain.KeychainError):
        keychain.get_or_create_master_key()


def test_key_material_repr_contains_no_secret():
    assert "f" * 32 not in repr(keychain.KeyMaterial(FIXTURE))


def test_security_command_uses_fixed_path_and_bounded_timeout(monkeypatch):
    calls = []

    def run(argv, **kwargs):
        calls.append((argv, kwargs))
        return reply()

    # Exercise the actual wrapper with subprocess execution replaced before any call.
    monkeypatch.setattr(subprocess, "run", run)
    REAL_RUN(["find-generic-password"])
    argv, options = calls[0]
    assert argv[0] == "/usr/bin/security"
    assert 0 < options["timeout"] <= 10


@pytest.mark.parametrize("failure", ["timeout", "os_error", "decode_error"])
def test_security_wrapper_errors_hide_secret_arguments(monkeypatch, failure):
    def run(argv, **kwargs):
        if failure == "timeout":
            raise subprocess.TimeoutExpired(argv, 5)
        if failure == "decode_error":
            raise UnicodeDecodeError("utf-8", b"PRIVATE_FIXTURE_\xff", 16, 17, "invalid byte")
        raise OSError("PRIVATE_FIXTURE_IN_EXCEPTION")

    monkeypatch.setattr(subprocess, "run", run)
    with pytest.raises(keychain.KeychainError) as caught:
        REAL_RUN(["add-generic-password", "-w", "PRIVATE_FIXTURE_IN_ARGUMENTS"])
    assert "PRIVATE_FIXTURE" not in str(caught.value)
    assert caught.value.__suppress_context__
