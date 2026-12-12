Changes since 0.0.4:

- **Progress on the card:** a new MCP tool, `update_progress`. Ask your agent to keep you posted and it pins the session and shows the current task and step (with a bar when the total is known) on its card, without notifications. Progress stays until the next update or until you unpin; it shows Done, or Stopped if the agent finished without marking it done. Done progress is cleared when you return to that session's terminal.

- **New version check:** when a newer release is on GitHub, an icon appears next to the refresh button; click it to open the release page. Checks the public repository every 6 hours (no account info sent); turn it off in Settings → Updates.
- **✕ always dismisses:** closing a request card now ends the wait even for a pinned session (before, it only collapsed the card and the request stayed). The pin stays.
- **Log:** each request records its target app, how long it waited, and which apps were in front meanwhile, to trace requests that weren't dismissed when you returned.
- **Settings → Open log file / Report a bug:** reveal hook.log in Finder, or open a new GitHub issue with version info filled in (no log is included; nothing is sent until you submit).
- **Antigravity usage:** reads it with `agy usage --json` (agy 1.5.28 or later). The old `agy -p "/usage"` could open a Google sign-in window when the token refresh failed, for example while offline.
- **Settings → Task complete:** two new switches. *Notify when a task completes* turns completion notices off entirely; *Reply from the notification or menu* off makes them notify-only, so the agent isn't held waiting for a reply. The first prompt of a session opened with + is unaffected.
- **Claude usage after a reset:** when usage drops within the same window (for example after using a limit reset), the menu now shows the new value instead of keeping the old, higher one. Values from the most recently active session win.
