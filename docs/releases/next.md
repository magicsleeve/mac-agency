Changes since 0.0.4:

- **Progress on the card:** a new MCP tool, `update_progress`. Ask your agent to keep you posted and it pins the session and shows the current task and step (with a bar when the total is known) on its card, without notifications. Progress stays until the next update or until you unpin; it shows Done, or Stopped if the agent finished without marking it done. Done progress is cleared when you return to that session's terminal.

- **New version check:** when a newer release is on GitHub, an icon appears next to the refresh button; click it to open the release page. Checks the public repository every 6 hours (no account info sent); turn it off in Settings → Updates.
