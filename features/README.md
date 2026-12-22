# Scenarios

`<area>/*.feature` describe what chidori does, in Given/When/Then and in the words of the glossary in [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md). They say what the user sees, not how the code does it. Older ones that still name code are reworded when their feature is next worked on.

No tool runs them. Swift tests in `Tests/` cover their steps, and each test file names its feature file at the top. The tag says which tests those are:

| Tag | Covered by |
|---|---|
| `@domain` | Pure tests of `ChidoriDomain` |
| `@services` | Service and actor tests with fake ports, or a temporary or in-memory catalog |
| `@persistence` | GRDB tests against a temporary SQLite file |
| `@filesystem` | Filesystem adapter tests in temporary folders |
| `@imaging` | Imaging adapter tests with synthetic photos, and videos made by ffmpeg |
| `@ui` | `ChidoriAppTests`: the app model, and views in windows that stay off the screen. VoiceOver, focus and real scrolling also need a try by hand |
| `@scripts` | Shell tests in `scripts/tests/` |
