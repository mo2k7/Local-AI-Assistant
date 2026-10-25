# Task 11 — host-scoped terminal networking

The experiment is off by default. `AI_AGENT_SHELL_HOST_SCOPED_NETWORK=1` adds an
exact host list to the existing network approval, then starts an authenticated
per-run proxy. Unsupported/dynamic destinations fail closed when enabled. This
implements the owner's later **no fallbacks** direction over the original plan's
unknown-host whole-network fallback. Flag-off behavior and read-only rules remain
unchanged; the separate backend P0 private-data finding is not addressed here.

The proxy imports browse_web's DNS resolver, complete public-address checks and
numeric-IP connector. Both plain HTTP and CONNECT enforce the host list before
DNS. Every answer is checked; redirects need another approved destination. The
native parser and engine require all eight exact environment keys to contain one
canonical URL bound to `network_proxy_port`, with network approval, no privileged
run and no app opening. Git argv runs receive the same validated environment.
Only outbound `localhost:<port>` is allowed; DNS, other ports and inbound network
remain denied. Existing whole-network profiles stay unchanged when no port is set.

Seatbelt rejects a numeric address in this rule and interprets localhost as both
IPv4 and IPv6. The backend therefore reserves IPv6 ::1 at the same random port
without listening; only the authenticated IPv4 proxy accepts connections. Failure
to reserve either endpoint refuses the run and cleans up the other. The credential
has 192 random bits and a dedicated shared redaction pattern; canonical URLs,
headers, bare tokens and stream splits are masked. Neither credentials nor output
are added to audit metadata.

A foreground run closes/drains its proxy on success, refusal, send failure,
exception or cancellation. A background job retains it until job end, Stop, chat
end, disconnect or replacement. Revocation closes the listener synchronously and
then drains owned connections. Native job notifications provide exit detection;
no task borrows an expired prompt's IPC sender.

## Failure-first evidence

Each check has its real command, exit status and wall time in matching `.json` and
`.log` files under `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`.

- `task11-proxy-red`: import failed because host inference/proxy did not exist.
  `task11-proxy-first`: 32 passed, one failed because a bare proxy password leaked.
- `task11-native-red`: three runtime failures on the old git-only override parser.
- `task11-plugin-red`: 13 failures, three passes; missing scope/approval/lifecycle.
- `task11-native-first`: a Swift Set construction error, fixed before execution.
  `task11-native-second`: the real sandbox rejected a numeric loopback SBPL host.
  `task11-loopback-probe2` confirmed localhost permits IPv4 and IPv6 on that port.
- `task11-ipv6-red`: the unused IPv6 endpoint could be bound by another service.
  `task11-reservation-failure-red`: socket creation failure left IPv4 listening.
  Both are now covered by passing cleanup tests.
- `task11-native-open-red`: a scoped capability could also enable app opening;
  the parser and execution path now both reject that combination.
- `task11-native-green` was a failed attempt despite its name: all five new scoped
  tests passed, but one existing four-key allowlist expectation needed to include
  the eight new *bound* proxy keys. That contract now reads both backend constants.
- `task11-app-stop-red`: owner Stop did not immediately revoke foreground egress.
  Stop now checks connection ownership and revokes before waiting for process exit.
- `task11-network-workload-first` and `task11-network-workload-diagnostic`: the
  fixture called pip by executable path, which the existing classifier deliberately
  treats as opaque and network-disabled. No DNS or proxy connection occurred.
  The fixture now explicitly selects its virtualenv using literal `PATH=… pip`;
  the command still requires ordinary approval. The path/classifier security rule
  was preserved, not broadened to trust arbitrary executables by basename.

## Verified local behavior

- `task11-reservation-failure-green`: 37 proxy/inference tests passed, 0.56 seconds
  pytest / 1.564 seconds wrapper, with resource/unraisable warnings fatal.
- `task11-proxy-lifecycle-green`: 169 proxy/tool/client tests passed before the
  final two owner-Stop cases, 6.69 seconds pytest / 7.902 seconds wrapper.
- `task11-app-stop-green`: 18 scoped approval/lifecycle tests passed, 0.85 seconds
  pytest / 1.978 seconds wrapper, including both foreground and background Stop.
- `task11-network-workload-qualified`: one real backend → native sandbox workload
  passed, 5.62 seconds pytest / 7.129 seconds wrapper. A local fake index supplied a
  wheel larger than 5 MiB through pip and the authenticated proxy. A curl HTTPS
  transfer used CONNECT and verified a generated local certificate with `--cacert`.
  Both files matched byte-for-byte; direct loopback access was denied and origins
  saw no proxy authorization header. All proxy handles closed. No external traffic,
  application launch or Keychain access occurred.
- `task11-mypy`: zero errors in 194 source files, 2.800 seconds.
- `task11-ruff-final`: repository clean, 0.678 seconds.

- `task11-native-shell-gate`: exit 0, **388 tests** reported passed, 220.816 seconds
  test time / 316.352 seconds including compilation. The existing opt-in
  `disclaimedChildIsNotAXTrusted` test stayed skipped. This covers scoped network,
  shared redaction/streaming, IPC, session/job lifecycle, wire fixtures and redesigned
  terminal behavior; it does not launch the app or claim live UI validation.

- `task11-shell-gate`: **2489 passed, one failed, zero skipped**, 288.29 seconds
  pytest / 290.021 seconds wrapper. All real workloads passed and teardown found
  zero processes, harness exit 0 and no refused app RPCs. The sole failure was the
  fixture-driven fuzz digest: inserting a proxy-token example changes the seeded
  generator's sample selection. `task11-fuzz-update` proved the **old 3000 cases
  still produce exactly the old digest**, then updated only `redact_fuzz_sha256`.
  The 897 classifier expectations and all fixed redaction samples were unchanged.

- `task11-perf-green`: **35 passed**, 24.55 seconds pytest / 43.874 seconds wrapper.
  This reruns the sole failed equivalence assertion and every performance test after
  the one-field fixture update; all Task 11 checks are now satisfied.

The combined gate measured a 5,244,066-byte proxy download in 481 ms. Default-mode
round-trip p50/p95 was 60.9/77.7 ms; engine 53/70 ms; overhead 7.5/9.3 ms.
Classifier CPU p50/p95 was 0.291/0.815 ms, 1 MiB output median 0.756 s, 40-command
burst 2.173 s, and a six-command batch 368.4 ms. The fixed performance budgets all
passed. These observed times are slower than the previous run and are reported
without claiming a controlled speed comparison or hiding the difference.

## Limits and compatibility

The exact budgets and wire contract are in `docs/shell-protocol.md`: 32 hosts,
512 authenticated requests, 128 MiB per connection, 512 MiB total, 120 seconds per
connection and bounded accepted clients. Browser defaults are untouched. These
are destination-host controls, not destination-port restrictions, TLS SNI/HTTP
Host inspection or protection against a multi-tenant approved service. Arbitrary
secret transformations are outside best-effort output masking; a process can read
its own ephemeral proxy capability. No trust/credential service was re-enabled.

Only pip and curl received real local network-tool validation here. Other package
managers have host-inference tests; their custom mirrors, additional CDN hosts,
proxy support and certificate behavior require owner-enabled product validation.
Servers, SSH and unknown/dynamic targets remain unsupported under the flag, with
no broad retry. Existing offline workflows continue without the capability.
