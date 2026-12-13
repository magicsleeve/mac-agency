Changes since 0.1.0:

- The Quit button's note now says what quitting does: while the menu bar app is quit, agents ask in their own prompts.
- `macagency-cli app` and `statusline` refuse unknown options and actions instead of treating them as uninstall. Updating the app copies the new version next to the old one first, so a failed copy no longer leaves the app missing.
- Claude usage keeps updating when Claude Code also runs as a subprocess (`claude -p`, Agent SDK). Those sessions have no status line, and their activity used to freeze the menu on an older value. After a usage window resets, its row stays visible as reset until the next value arrives.
