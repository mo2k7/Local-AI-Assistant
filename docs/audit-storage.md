# Audit storage

P0 WP0.8 implements A-16 and review H5. New audit records are encrypted with
AES-256-GCM by default and authenticated with a separate HMAC-SHA-256 chain key.
The process environment value `AI_AGENT_AUDIT_ENCRYPT=0` explicitly selects
plaintext records; it never disables HMAC or the Keychain requirement. Missing,
empty, malformed and unrecognized flag values keep encryption enabled. `.env`
cannot set this security flag (A-17).

## Keys and records

The existing 32-byte Keychain master key stays unchanged. Purpose derivation is
`HMAC-SHA-256(master, ASCII("<purpose>-key:v1"))`, shared with `MemoryStore` without
opening a database at audit startup. `audit-log` encrypts records; `audit-chain`
authenticates them. Keychain lookup failures are not treated as a missing item.
First-use creation is exclusive: concurrent losers re-read the winning key, never
replace it. The fixed `/usr/bin/security` invocation has a five-second timeout;
diagnostic errors do not include arguments or raw output. Offline export never
creates a missing Keychain entry.

The current encrypted envelope is an object with exactly `format`, `nonce` and
`ciphertext`; `format` is `audit-sealed-v2`, and AES-GCM AAD is
`audit-log-entry:v2`. The decrypted object has exactly `timestamp`, `event`,
`data` and `integrity`. Plaintext opt-out writes that same inner object directly.

`integrity` has exactly `version`, `prev_hash`, `entry_hash`. Its version is
`hmac-sha256-chain-v2`; the tag is the full 64 lowercase hex characters of
`HMAC-SHA-256(audit-chain-key, UTF8(prev_hash + "|" + canonical_event))`.
`canonical_event` is Python's `json.dumps(event_without_integrity, sort_keys=True,
allow_nan=False)` with default separators and ASCII escaping. The first previous
hash is empty. Duplicate JSON fields, non-finite numbers, unexpected fields,
unknown versions, mixed formats, invalid UTF-8, missing terminal newlines and
records over 1 MiB fail verification. Internal tags are never truncated or sent
through content redaction.

Metadata digests produced by `audit_digest` are `sha256:` plus the first 32
lowercase hex characters. The CLI shell, chat shell and computer-use audit
producers use this form. Arbitrary 64-character hex values still undergo secret
redaction; they are never automatically reinterpreted as digests. New migration
records contain only format identifiers, byte/record counts and digests. Existing
explicit prompt opt-in is unchanged; new backend-plan producers remain bound by
D-22's metadata-only rule.

## Migration and storage failures

Existing `sha256-chain-v1` plaintext records and the previous raw-master AES-GCM
envelope (`nonce`/`ciphertext`, AAD `audit-log-entry`) are validated before migration.
Unknown, unchained, malformed or wrong-key segments are preserved and refuse
startup. Legacy SHA verification establishes structural consistency, not
authenticity of historical events.

Migration copies the entire original segment, verifies the copy's chain and byte
digest, makes that archive mode `0400`, and flushes its file and directory. It
prepares and flushes a separate mode `0600` file containing a new authenticated
`audit_migrated` record, then atomically replaces the active name. The anchor
records `source_digest` (the complete original file's SHA digest),
`source_final_hash` (the old final chain tag in the public truncated digest form),
`source_bytes`, `records` and `source_format`. The archived bytes are unchanged.
An explicit switch between current encrypted and plaintext modes uses the same
procedure; one segment never mixes encodings.

Before commit, failure preserves the original active file. After commit, even a
directory-flush failure keeps the archive. A crash can leave duplicate archives
or an unused prepared file; neither is silently promoted or deleted on startup.
If the original disappears during copying, failure cleanup keeps the remaining
archive as evidence even when its flush failed; it never promotes that copy.
Prepared files and archives use the always-blocked `<audit-stem>.` name family.

All paths use held, no-follow directory/file descriptors. Files must be regular,
owner-owned and have one link. Existing shared parent directories are never
chmodded. New directories are `0700`, new active files are `0600`, and an append
is acknowledged only after file fsync (plus directory fsync for creation).
Directories writable by other users are refused unless the sticky bit protects
owner entries, as in the shared system temporary directory.
Partial writes stay as evidence and block further appends; the writer never
truncates or repairs them automatically.

Independent processes serialize operations with a directory flock, bounded to
two seconds, plus a reentrant per-instance mutex. Unchanged local file metadata
can reuse a verified chain head; external changes force a full bounded-record
scan. Previously observed tails must remain present. A different process's
rotation is accepted only when an archive indexed by the previous device/inode
contains the known tail and verifies with the HMAC key. Candidate lookup is
bounded to 4096 directory entries. File changes during verification/commit fail
closed. Use a dedicated audit directory to avoid unrelated lock contention.

Existing whole-segment rotation/retention behavior remains: ordinary archives are
exclusive `0600` copies, mixed-age or damaged segments are preserved byte for
byte, and a wholly expired segment is archived rather than rewritten/deleted.
Archive names are read-only through `AuditLogger`, including when inspected long
after their records expired. Directory fsync precedes removing the active name.

## Offline export and limits

`poetry run python -m agent_host.tools.decrypt_audit /path/to/audit.log` verifies
the entire segment before writing decoded JSONL to stdout. It also reads legacy
archives without migration. `--output /path/to/new-export.jsonl` creates an
exclusive mode `0600` file; an existing file, symlink or the input path is never
overwritten. Corrupt input returns a nonzero status with a content-free error.
JSON Unicode escapes, including lone surrogates in historical data, are preserved
in the exported JSONL without emitting invalid UTF-8.
Export is an explicit owner operation and produces plaintext; its output is not
an audit archive or a model-accessible tool.

An HMAC authenticates records only while the master key remains secret. There is
no external trusted checkpoint: replacement with a complete older valid history
across a process restart cannot be detected by this local chain alone. Migration
does not retroactively authenticate the old unkeyed log. No real Keychain,
physical Touch ID, live app or power-loss test is implied by unit/build evidence.
P6 still owns the asynchronous status/report service and Settings UI; P0 does not
advertise `audit.status` or remove its UI stub.
