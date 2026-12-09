Changes since 0.0.3:

- Terminal detection: remember the app that was frontmost when you sent a prompt as that session's terminal, so notifications are skipped and dismissed correctly in any terminal (e.g. Herdr, which reports `TERM_PROGRAM=ghostty`). Until the first prompt after updating, the previous guess is used.
