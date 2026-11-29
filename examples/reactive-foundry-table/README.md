# Reactive Foundry table

This example combines `List.filterEq`, `List.sortBy`, and a keyed `Each`
that renders native Foundry table rows. It starts on Archived, with no
matches. Draft displays two rows; Title descending reorders those same
rows. Both changes run locally on the loaded state.

Run it with the [verified Quickstart tools](../../docs/getting-started.md)
(`create-axonyx 0.8.10`, `cargo-axonyx 0.8.16`, runtime `0.9.1`):

1. From a scratch directory, run
   `create-axonyx table-demo --yes --template site --runtime-version 0.9.1`.
2. Copy [page.asx](page.asx) into `table-demo/app/reactive-table/page.asx`.
   The scaffold's layout loads the Foundry package.
3. From `table-demo`, run `cargo ax check`, then `cargo ax run dev`.
4. Open `http://127.0.0.1:3000/reactive-table`.

The source list is page state, not a database query. After the page loads,
filtering and sorting this list need no HTTP requests. Use the server to
query records that have not been loaded or to save changes.

The framework's `scripts/smoke-core-loop.ps1 -Template site` copies this
route into a fresh scaffold and checks the native table in its build output.

The default registry acceptance profile exercises the published versions:

```powershell
pwsh -File scripts/smoke-registry-beta.ps1
```

The profile installs the tools from crates.io, rejects path/git scaffold
dependencies, and checks HTML and the WASM asset in both dev and compiled
production. Chromium interaction coverage remains in the Runtime suite.
Keep the default registry profile pinned to already verified releases until
this acceptance run has passed.
