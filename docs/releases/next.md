Changes since 0.1.0:

- The Quit button's note now says what quitting does: while the menu bar app is quit, agents ask in their own prompts.
- `macagency-cli app` and `statusline` refuse unknown options and actions instead of treating them as uninstall. Updating the app copies the new version next to the old one first, so a failed copy no longer leaves the app missing.
- Claude usage keeps updating when Claude Code also runs as a subprocess (`claude -p`, Agent SDK). Those sessions have no status line, and their activity used to freeze the menu on an older value. After a usage window resets, its row stays visible as reset until the next value arrives.
- Fixed repeated "task done" notifications from Kiro. With Kiro CLI 3.10, the menu's Kiro usage check ran on the new agent engine, which answered `/usage` as a prompt and ran the Stop hook every few minutes. Usage checks now use the V2 engine, and hooks ignore commands Mac Agency starts itself.
- Fixed: a Claude approval card sometimes stayed after the command was approved in the terminal (or by auto mode) until the whole REPL script finished: quick commands are now caught the moment they start.
