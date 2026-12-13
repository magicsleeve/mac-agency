Changes since 0.1.0:

- The Quit button's note now says what quitting does: while the menu bar app is quit, agents ask in their own prompts.
- `macagency-cli app` and `statusline` refuse unknown options and actions instead of treating them as uninstall. Updating the app copies the new version next to the old one first, so a failed copy no longer leaves the app missing.
