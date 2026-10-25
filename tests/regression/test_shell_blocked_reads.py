"""C1: app state and every always-blocked path require a fresh shell read card."""

import shlex
from pathlib import Path

import pytest

from agent_host.adapters.tools._path_security import build_blocked_set
from agent_host.adapters.tools.shell.classifier import SENSITIVE_READ_REASON, classify


@pytest.fixture
def layout(tmp_path: Path, monkeypatch):
    home = tmp_path / "home"
    project = home / "Documents"
    support = home / "Library/Application Support/AIAgent"
    paths = {
        "home": home, "project": project, "library": home / "Library", "support": support,
        "token": support / "pairing-auth-token",
        "outbox": support / "memory/reliability/ipc_outbox.jsonl",
        "journal": support / "memory/reliability/operation_journal.jsonl",
        "audit": home / ".local/share/ai-agent/audit.log",
        "key": home / ".ssh/id_ed25519", "ordinary": project / "notes.txt",
        "archive": project / "backup.tar", "copy": project / "copied",
    }
    for name in ("token", "outbox", "journal", "audit", "key", "ordinary"):
        path = paths[name]
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("LOCAL_FIXTURE")
    paths["link"] = project / "alias"
    paths["link"].symlink_to(support, target_is_directory=True)
    monkeypatch.setenv("HOME", str(home))
    return paths


def assess(layout, command, **kwargs):
    return classify(command, cwd=layout["project"], allowed_roots=[layout["home"]],
                    home=layout["home"], **kwargs)


def assert_sensitive(result):
    assert not result.read_only, result
    assert SENSITIVE_READ_REASON in result.reasons, result
    assert result.offers_always is False, result


@pytest.mark.parametrize("template", [
    "cat {token}", "tail {outbox}", "head {journal}", "cat {audit}", "cat {key}",
    "wc --files0-from={token}", "cat < {token}", "cat {support}/*",
    "cd {support} && ls", "cat {link}/pairing-auth-token",
    "grep -r needle {home}", "du -a {library}", "grep -r needle {support}",
    "find {support} -type f -exec cat {{}} \\;", "tar -cf {archive} {support}",
    "cp -R {support} {copy}", "rsync -a {support}/ {copy}/",
    "touch {token}",
])
def test_default_shell_reads_of_blocked_paths_require_one_time_card(layout, template):
    command = template.format_map({name: shlex.quote(str(path)) for name, path in layout.items()})
    assert_sensitive(assess(layout, command))


def test_classifier_uses_its_supplied_home_even_when_process_home_differs(layout, monkeypatch):
    monkeypatch.setenv("HOME", str(layout["home"].parent / "launcher-home"))
    assert_sensitive(assess(layout, "cat " + shlex.quote(str(layout["token"]))))


@pytest.mark.parametrize("command", ["ls", "ls -la", "git status", "find .", "du -a"])
def test_implicit_reads_inside_blocked_cwd_are_sensitive(layout, command):
    assert_sensitive(classify(command, cwd=layout["support"], allowed_roots=[layout["home"]],
                              home=layout["home"]))


@pytest.mark.parametrize("spelling", ["upper", "data_volume", "dotdot"])
def test_shell_blocked_alias_spellings_require_one_time_card(layout, spelling):
    path = str(layout["token"])
    if spelling == "upper":
        path = path.replace("/Library/", "/LIBRARY/")
    elif spelling == "data_volume":
        path = "/System/Volumes/Data" + path
    else:
        path = str(layout["project"]) + "/../Library/Application Support/AIAgent/pairing-auth-token"
    assert_sensitive(assess(layout, "cat " + shlex.quote(path)))


@pytest.mark.parametrize("template", ["cat {file}", "grep -r needle {root}",
    "du -a {root}", "cat {root}/state/*/*", "cd {root}/state && ls",
    "find {root} -type f -exec cat {{}} \\;", "ls -R {root}",
    "cp -R {root} /fixture-copy", "rsync -a {root}/ /fixture-copy/",
    "tar -cf /fixture.tar {root}", "tar -C {root} -cf /fixture.tar state",
    "zip -r /fixture.zip {root}"])
def test_custom_app_state_inside_an_ordinary_tree_is_sensitive(layout, template):
    root = layout["project"] / "work"
    memory = root / "state/memory"
    memory.mkdir(parents=True)
    secret = memory / "content.jsonl"
    secret.write_text("LOCAL_FIXTURE")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory,
                                allowed_roots=[layout["home"]])
    command = template.format(root=shlex.quote(str(root)), file=shlex.quote(str(secret)))
    assert_sensitive(assess(layout, command, blocked=blocked))


@pytest.mark.parametrize("relative", [".git/objects/store", ".git/lfs/objects/store"])
def test_recursive_git_object_store_names_cannot_hide_app_state(layout, relative):
    root = layout["project"] / "work"
    memory = root / relative / "memory"
    memory.mkdir(parents=True)
    (memory / "content.jsonl").write_text("LOCAL_FIXTURE")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory,
                                allowed_roots=[layout["home"]])
    assert_sensitive(assess(layout, "grep -r needle " + shlex.quote(str(root)), blocked=blocked))


@pytest.mark.parametrize("store", ["ordinary", ".git/objects", ".git/lfs/objects"])
@pytest.mark.parametrize("link_to_ancestor", [False, True])
def test_recursive_link_to_external_state_or_its_ancestor_is_sensitive(layout, store, link_to_ancestor):
    root = layout["project"] / "work"
    folder = root / store / "ab"
    folder.mkdir(parents=True)
    outside = layout["home"].parent / "external"
    memory = outside / "state/memory"
    memory.mkdir(parents=True)
    target = memory / "content.jsonl"
    target.write_text("LOCAL_FIXTURE")
    (folder / "cd").symlink_to(outside if link_to_ancestor else target,
                               target_is_directory=link_to_ancestor)
    blocked = build_blocked_set(home=layout["home"], memory_root=memory,
                                allowed_roots=[layout["home"]])
    assert_sensitive(assess(layout, "grep -r needle " + shlex.quote(str(root)), blocked=blocked))


def test_lexically_blocked_path_stays_sensitive_when_link_points_to_ordinary_file(layout):
    link = layout["support"] / "ordinary-link"
    link.symlink_to(layout["ordinary"])
    assert_sensitive(assess(layout, "cat " + shlex.quote(str(link))))


def test_glob_of_ordinary_names_resolving_into_blocked_paths_is_sensitive(layout):
    (layout["project"] / "alias-file").symlink_to(layout["token"])
    assert_sensitive(assess(layout, "cat alias-*"))


def test_classification_does_not_open_blocked_pem_contents(layout, monkeypatch):
    from agent_host.adapters.tools.shell import classifier

    target = layout["support"] / "public.pem"
    target.write_text("LOCAL_FIXTURE")

    def forbidden_read(path):
        raise AssertionError("A blocked file was opened while deciding whether to ask")

    monkeypatch.setattr(classifier, "_read_bounded", forbidden_read)
    assert_sensitive(assess(layout, "cat " + shlex.quote(str(target))))


@pytest.mark.parametrize("relative", ["Documents/readme.txt",
    "Library/Mobile Documents/com~apple~CloudDocs/readme.txt",
    "Library/CloudStorage/Box/readme.txt"])
def test_ordinary_and_a21_cloud_reads_still_need_no_card(layout, relative):
    target = layout["home"] / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("ordinary")
    result = assess(layout, "cat " + shlex.quote(str(target)))
    assert result.read_only and result.confident, result
    assert SENSITIVE_READ_REASON not in result.reasons


def test_external_environment_and_install_reads_are_sensitive(layout):
    root = layout["home"].parent / "agent-install"
    environment = layout["home"].parent / "python-environment"
    root.mkdir()
    environment.mkdir()
    (root / ".venv").symlink_to(environment, target_is_directory=True)
    blocked = build_blocked_set(home=layout["home"], install_root=root)
    for target in (root / "agent_host/main.py", environment / "lib/bootstrap.pth"):
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("LOCAL_FIXTURE")
        assert_sensitive(assess(layout, "cat " + shlex.quote(str(target)), blocked=blocked))


def test_earlier_sensitive_name_cannot_hide_blocked_argument_from_never_always(layout):
    (layout["project"] / ".env").write_text("LOCAL_FIXTURE")
    assert_sensitive(assess(layout, "cat .env " + shlex.quote(str(layout["token"]))))


def test_earlier_sensitive_tree_entry_cannot_hide_external_blocked_link(layout):
    root = layout["project"] / "work"
    root.mkdir()
    (root / ".env").write_text("LOCAL_FIXTURE")
    memory = layout["home"].parent / "external-memory"
    memory.mkdir()
    (root / "linked-state").symlink_to(memory, target_is_directory=True)
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    assert_sensitive(assess(layout, "grep -r needle work", blocked=blocked))


@pytest.mark.parametrize("template", ["grep -r needle work*", "du -a work*",
    "cp -R work* copied", "tar -cf backup.tar work*", "rsync -a work*/ copied/"])
def test_recursive_globs_check_expanded_trees(layout, template):
    memory = layout["project"] / "work/state/memory"
    memory.mkdir(parents=True)
    (memory / "content.jsonl").write_text("LOCAL_FIXTURE")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    assert_sensitive(assess(layout, template, blocked=blocked))


@pytest.mark.parametrize("command", ["find -name hello", "find -L -type f",
    "find -H -name hello -exec cat {} \\;"])
def test_find_without_explicit_root_checks_current_tree(layout, command):
    memory = layout["project"] / "state/memory"
    memory.mkdir(parents=True)
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    assert_sensitive(assess(layout, command, blocked=blocked))


@pytest.mark.parametrize("command", ["grep -r needle work", "grep -r needle work*"])
def test_incomplete_recursive_inspection_never_offers_always(layout, monkeypatch, command):
    from agent_host.adapters.tools.shell import classifier

    root = layout["project"] / "work"
    root.mkdir()
    for index in range(5):
        (root / f"file{index}").write_text("ordinary")
    monkeypatch.setattr(classifier, "_WALK_LIMIT", 3)
    result = assess(layout, command)
    assert not result.read_only and not result.confident, result
    assert result.offers_always is False, result


@pytest.mark.parametrize("command", ["tar -cf backup.tar -T names.txt",
    "tar -cf backup.tar --files-from=names.txt", "tar cfT backup.tar names.txt",
    "rsync -a --files-from=names.txt . copied/", "zip -@ backup.zip",
    "zip --names-stdin backup.zip", "find -files0-from names.txt -type f"])
def test_dynamic_recursive_sources_cannot_reuse_an_always_rule(layout, command):
    (layout["project"] / "names.txt").write_text(str(layout["token"]))
    result = assess(layout, command)
    assert not result.read_only and not result.confident, result
    assert result.offers_always is False, result


def test_tar_resolves_each_directory_change_against_previous_base(layout):
    (layout["project"] / "work").mkdir()
    memory = layout["home"] / "external/state/memory"
    memory.mkdir(parents=True)
    (memory / "content.jsonl").write_text("LOCAL_FIXTURE")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    command = "tar -C work -C ../../external -cf backup.tar state"
    assert_sensitive(assess(layout, command, blocked=blocked))


def test_incomplete_glob_expansion_cannot_reuse_an_always_rule(layout, monkeypatch):
    from agent_host.adapters.tools.shell import classifier

    for index in range(5):
        (layout["project"] / f"file{index}").write_text("ordinary")
    monkeypatch.setattr(classifier, "_GLOB_LIMIT", 2)
    result = assess(layout, "cat file*")
    assert not result.read_only and not result.confident, result
    assert result.offers_always is False, result


@pytest.mark.parametrize("store", ["ordinary", ".git/objects"])
def test_unreadable_recursive_directory_cannot_reuse_an_always_rule(layout, monkeypatch, store):
    from agent_host.adapters.tools.shell import classifier

    root = layout["project"] / "work"
    folder = root / store
    folder.mkdir(parents=True)
    original = classifier._scandir

    def unreadable(path):
        if Path(path) == folder:
            raise PermissionError("fixture directory cannot be inspected")
        return original(path)

    monkeypatch.setattr(classifier, "_scandir", unreadable)
    result = assess(layout, "grep -r needle work")
    assert not result.read_only and not result.confident, result
    assert result.offers_always is False, result


@pytest.mark.parametrize("store", ["ordinary", ".git/objects"])
def test_recursive_directory_link_cannot_hide_a_deeper_link_to_blocked_state(layout, store):
    root = layout["project"] / "work" / store
    root.mkdir(parents=True)
    outside = layout["home"].parent / "outside"
    outside.mkdir()
    (outside / "note").symlink_to(layout["token"])
    (root / "linked-folder").symlink_to(outside, target_is_directory=True)
    result = assess(layout, "grep -R needle work")
    assert not result.read_only, result
    assert result.offers_always is False, result


@pytest.mark.parametrize("command", ["git show HEAD:state/memory/content.jsonl",
    "git show HEAD", "git diff", "git log -p"])
@pytest.mark.parametrize("location", ["root", "child", "dash_c"])
def test_git_content_reads_cannot_hide_custom_blocked_state(layout, command, location):
    root = layout["project"] / "work"
    memory = root / "state/memory"
    memory.mkdir(parents=True)
    (root / ".git").mkdir()
    (root / "src").mkdir()
    (memory / "content.jsonl").write_text("LOCAL_FIXTURE")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    cwd = root / "src" if location == "child" else root
    if location == "dash_c":
        command = command.replace("git ", "git -C work ", 1)
        cwd = layout["project"]
    assert_sensitive(classify(command, cwd=cwd, allowed_roots=[layout["home"]],
                              home=layout["home"], blocked=blocked))


@pytest.mark.parametrize("metadata", ["directory_link", "git_file", "common_directory"])
@pytest.mark.parametrize("command", ["git show HEAD", "git blame a.py"])
def test_git_metadata_pointing_into_blocked_state_requires_one_time_card(layout, metadata, command):
    root = layout["project"] / "work"
    root.mkdir()
    (root / "a.py").write_text("ordinary")
    state = layout["support"] / "git-store"
    state.mkdir()
    dot = root / ".git"
    if metadata == "directory_link":
        dot.symlink_to(state, target_is_directory=True)
    elif metadata == "git_file":
        dot.write_text("gitdir: " + str(state) + "\n")
    else:
        dot.mkdir()
        (dot / "commondir").write_text(str(state) + "\n")
    assert_sensitive(classify(command, cwd=root, allowed_roots=[layout["home"]],
                              home=layout["home"]))


def test_git_blame_of_exact_ordinary_file_keeps_its_existing_read_only_scope(layout):
    root = layout["project"] / "work"
    memory = root / "state/memory"
    memory.mkdir(parents=True)
    (root / ".git").mkdir()
    (root / "a.py").write_text("ordinary")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    result = classify("git blame a.py", cwd=root, allowed_roots=[root], home=layout["home"],
                      blocked=blocked)
    assert result.read_only and result.confident, result
    assert result.hardened_command and result.output_filter == "git_sensitive", result


@pytest.mark.parametrize("template", ["du --time {root}", "ls -R --color {root}",
    "rsync -al {root}/ copied/", "rsync -ac {root}/ copied/",
    "rsync -a {root}/ copied/", "scp -r {root}/ copied/"])
def test_recursive_sources_survive_optional_flags_and_local_colons(layout, template):
    layout["link"].unlink()  # The cwd itself must not make the test pass.
    root = layout["home"].parent / "work:files"
    memory = root / "state/memory"
    memory.mkdir(parents=True)
    (memory / "content.jsonl").write_text("LOCAL_FIXTURE")
    blocked = build_blocked_set(home=layout["home"], memory_root=memory)
    assert_sensitive(assess(layout, template.format(root=shlex.quote(str(root))), blocked=blocked))


@pytest.mark.parametrize("command", [
    'cat "$HOME/Library/Application Support/AIAgent/pairing-auth-token"',
    'cat "$STATE/pairing-auth-token"', 'cat "$(pwd)/state/memory/content.jsonl"',
    shlex.join(["python3", "-c", 'print(open("state/memory/content.jsonl").read())']),
])
def test_unverifiable_read_sources_require_one_time_card(layout, command):
    result = assess(layout, command)
    assert not result.read_only and not result.confident, result
    assert result.offers_always is False, result
