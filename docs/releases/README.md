# Release notes

One file per version. `next.md` collects user-facing changes since the last release; add a line when such a change is committed.

To release: rename `next.md` to `<version>.md`, then
`gh release create v<version> dist/MacAgency-<version>.zip --notes-file docs/releases/<version>.md`.
