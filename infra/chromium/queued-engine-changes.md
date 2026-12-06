# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)

No queued changes. Extension management and shutdown worker priority are included in enginebatch.
