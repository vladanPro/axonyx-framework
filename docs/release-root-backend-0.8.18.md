# CLI 0.8.18: compiled backend routes outside /api

The API report/compiler accepted arbitrary declared paths, but the compiled
production server dispatched only paths beginning `/api/`. Thus a registered
`GET /sitemap.xml` incorrectly returned the page/static fallback's 404.

Production generation now embeds the declared backend path patterns. Dispatch
and browser mutation/CSRF checks use the same path decision. Static/dynamic paths
and query strings share the existing route matcher. Existing `/api/` admission
and app-page fallback remain unchanged. No new syntax or generic routing bypass
is introduced. Reserved internal endpoints keep their existing precedence.

The compiled actions regression includes an actual root XML callback through
finalization/validation, a dynamic `/feeds/:slug`, a non-/api POST with denied
missing/cross-origin CSRF and an admitted valid proof. It also retains the
existing `/api/guide` app-page fallback checks.

The runtime dependency/default target is 0.9.4, which corrects the XML MIME
validation omission in 0.9.3. Core is unchanged. The source scaffolder defaults
are aligned with that tested runtime and prepared as 0.8.11, but its publication
is outside this runtime/CLI patch release.
This is release preparation, not proof of publication or application deploy.
