from dataclasses import replace

import pytest

from agent_host.adapters.storage.receipt_store import SealedReceiptStore
from agent_host.contracts.types.receipts import ReceiptRecord, TaskCounts
from agent_host.contracts.types.task_context import new_task_id


@pytest.fixture
def receipt():
    return ReceiptRecord(1, new_task_id(), 'prompt', None, (), 'request', 'session',
                         'Private title', 'direct', False, 'running', 'running', None,
                         100, None, None, None, None, 100, (), 0, 0, (), 0, (), 0, (), 0,
                         (), TaskCounts(), None)


def test_round_trip_and_private_modes(tmp_path, receipt):
    root = tmp_path / 'receipts'
    store = SealedReceiptStore(root, bytes(32))
    store.save(receipt)
    assert store.load(receipt.task_id).record == receipt
    assert root.stat().st_mode & 0o777 == 0o700
    path = root / (receipt.task_id + '.bin')
    assert path.stat().st_mode & 0o777 == 0o600
    assert b'Private title' not in path.read_bytes()


def test_swapped_task_files_fail_aad(tmp_path, receipt):
    store = SealedReceiptStore(tmp_path / 'receipts', bytes(32))
    store.save(receipt)
    other = replace(receipt, task_id=new_task_id())
    store.save(other)
    root = tmp_path / 'receipts'
    (root / (other.task_id + '.bin')).write_bytes((root / (receipt.task_id + '.bin')).read_bytes())
    assert store.load(other.task_id).state == 'damaged'
    assert SealedReceiptStore(root, b'X' * 32).load(receipt.task_id).state == 'damaged'


def test_invalid_names_and_symlinks_never_opened(tmp_path, receipt):
    root = tmp_path / 'receipts'
    store = SealedReceiptStore(root, bytes(32))
    store.save(receipt)
    outside = tmp_path / 'owner.bin'
    outside.write_bytes(b'owner data')
    second = new_task_id()
    (root / (second + '.bin')).symlink_to(outside)
    assert store.load(second).state == 'damaged'
    assert store.load('../owner').state == 'damaged'
    assert second not in store.stored_task_ids()
    store.delete_all()
    assert outside.read_bytes() == b'owner data'


def test_newer_schema_left_untouched(tmp_path, receipt):
    from agent_host.memory.sealed_file import SealedDocument
    root = tmp_path / 'receipts'
    store = SealedReceiptStore(root, bytes(32))
    path = root / (receipt.task_id + '.bin')
    SealedDocument(path, bytes(32), ('receipt:v1:' + receipt.task_id).encode(), 10000).save(
        {'schema_version': 2})
    before = path.read_bytes()
    assert store.load(receipt.task_id).state == 'unsupported'
    assert path.read_bytes() == before


def test_tampered_and_malformed_fields_are_damaged(tmp_path, receipt):
    from agent_host.memory.sealed_file import SealedDocument
    root = tmp_path / 'receipts'
    store = SealedReceiptStore(root, bytes(32))
    store.save(receipt)
    path = root / (receipt.task_id + '.bin')
    data = bytearray(path.read_bytes())
    data[len(data) // 2] ^= 1
    path.write_bytes(data)
    assert store.load(receipt.task_id).state == 'damaged'
    from agent_host.contracts.types.errors import AdapterError
    with pytest.raises(AdapterError):
        store.save(receipt)
    assert path.read_bytes() == bytes(data)
    SealedDocument(path, bytes(32), ('receipt:v1:' + receipt.task_id).encode(), 10000).save(
        {'schema_version': True})
    assert store.load(receipt.task_id).state == 'damaged'


def test_unsupported_file_cannot_be_overwritten_or_deleted(tmp_path, receipt):
    from agent_host.contracts.types.errors import AdapterError
    from agent_host.memory.sealed_file import SealedDocument
    root = tmp_path / 'receipts'
    store = SealedReceiptStore(root, bytes(32))
    path = root / (receipt.task_id + '.bin')
    SealedDocument(path, bytes(32), ('receipt:v1:' + receipt.task_id).encode(), 10000).save(
        {'schema_version': 2})
    before = path.read_bytes()
    with pytest.raises(AdapterError):
        store.save(receipt)
    with pytest.raises(AdapterError):
        store.delete(receipt.task_id)
    assert store.delete_all() == 0 and path.read_bytes() == before


def test_negative_nested_values_rejected(tmp_path, receipt):
    from agent_host.contracts.types.errors import AdapterError
    from agent_host.contracts.types.receipts import FileOpEntry
    store = SealedReceiptStore(tmp_path / 'receipts', bytes(32))
    invalid = replace(receipt, ops=(FileOpEntry('op-a', 1, 'move', '/a', '/b', 'done', -1, 0),))
    with pytest.raises(AdapterError):
        store.save(invalid)


def test_real_usage_wire_round_trip(tmp_path, receipt):
    from agent_host.contracts.types.usage import Usage
    usage = Usage(1, 1, ('gemini-model',), 10, 20, None, 42, 'direct', False).to_wire()
    store = SealedReceiptStore(tmp_path / 'receipts', bytes(32))
    record = replace(receipt, usage=usage)
    store.save(record)
    assert store.load(record.task_id).record.usage == usage


def test_older_undo_specs_load_without_a_workspace_or_tree_digest(tmp_path, receipt):
    from agent_host.adapters.storage.receipt_store import encode
    from agent_host.contracts.types.receipts import FileOpEntry, UndoFingerprint, UndoSpec, new_op_id

    store = SealedReceiptStore(tmp_path / 'receipts', bytes(32))
    spec = UndoSpec('to_trash', '/work/item', None, UndoFingerprint(
        'dir', 1, 2, 3, 4, child_count=1, child_names_sha256='a' * 64), 500)
    op = FileOpEntry(new_op_id(), 1, 'copy', '/work/original', '/work/item',
                     'done', 10, 1, undo=spec)
    stored = replace(receipt, ops=(op,))
    wire = encode(stored)
    old_spec = wire['ops'][0]['undo']
    del old_spec['workspace_id']
    del old_spec['fingerprint']['tree_sha256']
    store._document(stored.task_id).save(wire)
    assert store.load(stored.task_id).record == stored

    old_spec['fingerprint']['unexpected'] = 'field'
    store._document(stored.task_id).save(wire)
    assert store.load(stored.task_id).state == 'damaged'
