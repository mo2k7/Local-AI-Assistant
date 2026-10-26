# Desktop reliability decision page

Buildless local-only HTML/CSS/JS. No dependency installation, external assets, analytics,
application IPC or permission controls. Source excerpts refer to review base 297eb54.

From this checkout:

```sh
python3 -m http.server 8766 --bind 127.0.0.1 --directory docs/design/desktop-reliability
```

Open http://127.0.0.1:8766/. Only this directory is served. Stop that server with Ctrl-C.

Preferences are stored in this browser under a versioned localStorage key. Exports contain
planning preferences and proposed targets, never app data. Save/Export does not start work or
authorize permission changes. Storage failure leaves the page and exports usable.

The wireframe is illustrative. Native feature availability and verification must be checked in
`IMPLEMENTATION.md`; a page preview is not evidence that app/backend phases are complete.
