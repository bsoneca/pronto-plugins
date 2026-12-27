# errors

What an app's pages throw, for its operator: uncaught errors, unhandled rejections and failed
loads, grouped into issues, counted per release and searchable, as Sentry does, self-hosted.

## Why GlitchTip

[GlitchTip](https://glitchtip.com) (AGPL) speaks the Sentry protocol, so any Sentry SDK or a small
reporter of our own sends to it. It is one process (web, ingest and tasks) with its queue in its own
Postgres, about 120 MiB at rest (PRONTO-187, measured on a k3s node). Weighed against it:

- **Self-hosted Sentry** needs 16 GiB or more, plus Kafka, ClickHouse, Redis and Snuba.
- **Highlight.io** needs ClickHouse, Kafka and Redis, and its open-source edition is in maintenance.
- **Errors as log lines in VictoriaLogs** have no grouping, no issue states and no source maps.

## On a metal cluster

`bin/pronto-errors metal` ([`metal.nu`](metal.nu)) runs GlitchTip in namespace `errors` behind the
node's tunnel, with its database (CloudNativePG) beside it. Every secret is generated in-cluster.
Sign-up and new organizations are off. The one account is `owner@<domain>`, in organization `pronto`,
and each project named gets one. The run prints each project's id and public key, which a page sends.

The app names its server once, in its `errors_spec.cue`, and the run reads it from there with the
app's project (`slug`):

```cue
errors: #Errors & {
	server: {ssh: "user@203.0.113.7", kubeconfig: "$HOME/.kube/config", domain: "errors.example.com"}
	slug:   "my-app"
}
```

```sh
bin/pronto-errors metal ../my-repo/apps/my-app
```

`metal` also takes `--backup s3://bucket/folder --backup-endpoint https://…`, required (or an explicit `--no-backup`): the
database's WAL is archived off the node and a base backup runs nightly, as the node's other databases (common/db_backup.nu).
Its keys are the Secret `errors-db-backup-s3` (`ACCESS_KEY_ID`, `ACCESS_SECRET_KEY`), put in the namespace first; the run
refuses without it, and fails unless the live Cluster holds the backup after the apply.

Flags still do it by hand, and win over the app's spec:
`bin/pronto-errors metal --ssh user@203.0.113.7 --kubeconfig '$HOME/.kube/config' --domain errors.example.com --projects my-app`.

The server also gives the door's `upstream` (`https://<domain>`) and the command that reads the
source maps' upload token from the node; either can still be written by hand. The domain is a proxied
CNAME onto the node's tunnel. To sign in, copy the owner's password without printing it:

```sh
ssh user@203.0.113.7 'KUBECONFIG=$HOME/.kube/config kubectl get secret owner -n errors -o jsonpath={.data.password} | base64 -d' | pbcopy
```

## Installing it in an app

`bin/pronto-errors <app-dir>` writes the reporter, the door's route, the stand-in and a seeded
`errors_spec.cue`. Write the server and the slug, run `metal`, then write the `project` and `key` it
printed, and the acceptance ids the scenarios hold (`scenarios.accepts`). From then on the app's
generate writes `tests/scenarios/errors_plugin.cue`: `error_tracking`, a thrown error reaching the
stand-in through the door on a host launch, and `error_tracking_tester`, a `production` check that signs in
as a tester (`scenarios.tester` names the actor); a flip lists it and does not run it (PRONTO-284).

## What a page sends

A page reports to its own origin, never to GlitchTip's domain: the app's door routes
`/e/api/<project>/envelope/` to GlitchTip's ingest, so `connect-src` stays `'self'`. The reporter
(`shell/hatches/errors/errors.js`, a host-DOM hatch on every screen) is ours, with
no SDK, so it needs no script from another host and runs under the page's Trusted Types.

It reports:

- an uncaught error (`error` event), with its type, message and stack frames (filename, function,
  line and column, read from `error.stack` in Chrome's or Firefox's and Safari's format);
- an unhandled promise rejection;
- a script, link or image that failed to load (the window's capture phase sees the element's `error`).

Each is one Sentry envelope, a `POST` with `fetch` (`keepalive`, no credentials) to
`/e/api/<project>/envelope/?sentry_key=<key>&sentry_version=7`. An event carries `platform:
"javascript"`, `level: "error"`, `environment: "production"`, the `release`, the exception, and
`request.url`: the page's origin alone, never its path: a path can hold an id or an invite code, and a code can look like a word.
Wherever an address stands (a message, a frame, a failed load) the rule is the same:

- A path on the page's own host (whatever its scheme, user, port or case) is sent only when safe: exactly a file of the release's list
  (`#pronto-assets`), or letters, digits and `._~/@+-` with no `..`, ending `.js` or `.mjs` or under a path of the framework's own data
  (`SAFE_PREFIXES` in errors.js: `/electric/`, the sync plane's shapes, from omnishell's data-sync.js; `/auth/`, the auth service, from
  omnishell's shell.js and identity/host.cue; `/ofrep/`, the flag lookups; and the reporter's own prefix). Any other is `:path`.
- In a message, any `/` with a non-space after it and no letter or digit before it starts an address (`and/or`, `1 / 2` and `</div>`
  stay; `</join/x>` does not, and in a function name a `/` after `<` is kept only when a letter, digit or one of `_$/])` comes before the `<`). It ends only at a space, a quote or `<` `>`, since a data request holds raw commas and brackets; an
  apostrophe (which `encodeURIComponent` leaves in a name) ends it only when closing punctuation (`?` too) and then a space, a quote, `<` `>` or the
  end of the text follow and no apostrophe comes right after it (`O''Brien`), else it is part of the address; another host's path also stops at an apostrophe; the punctuation at its very end is kept. It is judged whole: its query and hash go, and a path on our host holding `,` `;` `|` or a bracket
  is not safe, so a list of our addresses is one `:path`. `\/` is read as `/`; our host with no scheme, even with a port, is read as an
  address. Then a bare `?key=…` is cut to its end, a `%2F` token is `:path`, and the page's own decoded path, query and hash (`:path`,
  `:query`, `:hash`, with the rest of their address; not where a letter or digit follows, so `#1` leaves `#130`) are masked. A UUID is
  `:id`; `data:` keeps its scheme. A message is masked, then cut to 1,000 characters.
- Another host's address keeps its path in a message (up to the first `,` `;` or `|`) and in a script or link; an image of another host
  is its origin alone; `data:` and `blob:` are their scheme alone. A frame's file is never resolved against the page (a relative name
  stays as written; an `eval at …` file is `<eval>`); a failed script, link or image is named by the address its element writes (none for
  a `srcset` alone). A debug ID is skipped for a frame that is only an origin, a scheme or `<eval>`.

What can still reach the operator: `join/x` with no slash before it, `join?x`, backslash paths, a host with a trailing dot, double encoding
(`%252F`), the hash of a page already left, a path right after an escaped newline (a literal `\n`), `user@our-host/path` with no scheme; text after a space, a quote, or an apostrophe that closes an address (in `a'.'b` and `a'?'b` the address ends at the first apostrophe); any path under a safe prefix or ending `.js`;
another host's path in a message. A failure of the very first screen is not recorded at all, because the reporter loads as part of a screen. A failed prefetch (a `<link>`) still leaves its own `LoadError` until
PRONTO-5224, so a screen can have two records. A message or a frame that now reads differently, and an error with no frames (grouped by
its message alone), may open a new issue once after this version. The release is a digest of the page's own entry map
(`#pronto-assets`, which names every file the page loads by content address), so it changes with each release and with nothing else; a
page served without one says `unknown`.

A screen that fails to open, or passes the shell's 15-second limit, is reported too (the Navigation API's `navigateerror`, or, in a
browser with none, the page's rejection or error event): one event of type `ScreenError`, whose message is `<screen>: <kind>`. The
screen is one of the page's own (`#pronto-assets`' `screens`), else `unknown`; the kind is `timeout`, `missing` (404 or 410), `server`
(5xx), `unanswered` or `other`. With no Navigation API only a failure the reporter can tell from its words is a `ScreenError`: the
15-second limit, and a file of the release that nothing answered, or answered `NNN fetching` (a 403 is the kind `other`). Any other
failure to open there (a screen's own program error) cannot be told from any other error, and is reported as that error, with its masked
message. The 15-second limit names the screen the shell holds as `current` when it fires (shell.js `timedOut()`): the new one once it is staged,
but the one on show while the shell still waits to leave it (its writes, the destination's catalogue), and the address's own only when
neither is held, so a `timeout` can name the screen being left. A record holds no message of the
error, no stack and no path. A navigation a later click cancelled is no failure and leaves none.

It sends no user, no cookie, no breadcrumb and nothing a reader typed. The door drops the `Cookie`,
`Authorization` and `Referer` headers and every header that carries the sender's address
(`X-Forwarded-For`, `X-Real-Ip`, `Forwarded`, `Cf-Connecting-Ip`), so GlitchTip never holds a player's IP,
and caps a body at 64KB.

At most one report of each message, and twenty events a page load. It reports only while the
pronto-flags flag `error_tracking` is true, asked over OFREP at `/ofrep/` on the same origin; what is
thrown before the flag answers is held, then sent or dropped. Omitting `flag` keeps this default.
After rollout, set `flag: ""` in `errors_spec.cue` to report without a flag lookup. The same checks
run as `error_reports` and `error_reports_tester` without flag requirements.

`detailFlag` (spec field, default none, never `flag`) names a second pronto-flags flag, asked the same way, which lets
pronto-journeys' reporter send an error's message, top script frames, a browser tag and the screen in its beacon
(`globalThis.__prontoErrorDetail`); off, pending, unnamed or unreadable, an error leaves as its name alone. The page shows the answer as `<html data-error-detail="on|off|failed">`: `failed` is a lookup that could not be read (a network failure, an HTTP error, invalid JSON), logged to the console apart from GlitchTip, and kept off for the page's life. Name it in
flags_spec.cue as `default: false, local: true`; the plugin writes its scenario and its production check, which look
for the browser tag in the beacon `detailBeacon` names (default `/telemetry`, the journeys endpoint).

`objectDetailFlag` optionally names a separate flag for plain-object throws and rejections. The loader publishes its decision as `globalThis.__prontoObjectErrorDetail`. Journeys reads object fields only when both detail flags answer true. Declare the flag off by default and on locally, with app cases for both decisions.

## Source maps

An error in GlitchTip shows its original file, function and line, not the minified bundle's. Each
bundle carries a debug ID (a UUID from its own SHA-256), appended by the app's build
(`deno run -A errors/sourcemaps.ts inject`, the bundles `sourcemaps.files` lists), so no line of it
moves. On load the bundle records its ID under its own stack (Sentry's `_sentryDebugIds`), and the
reporter sends, with each event, the IDs of the bundles its frames run through (`debug_meta`).

The maps are never served or committed. After each release, release-cron's step runs
`errors/sourcemaps.ts upload` in the tree released: it builds the bundles again with hidden maps
(`sourcemaps.build`, into the folder `ERRORS_MAPS_OUT` names), refuses unless each is byte-identical to
the committed one, and sends the maps with sentry-cli as a debug-ID artifact bundle to the project
`slug` of organization `org`. It signs with the token the Secret `upload` holds, which `metal` makes and
gives the owner's API token (upload scopes only); `sourcemaps.token` is the command that prints it:

```cue
errors: #Errors & {
	project: 1, key: "…", upstream: "https://errors.example.com", slug: "shop"
	sourcemaps: {
		files: ["shell/hatches/game/game.js"]
		build: "cd src && vite build" // writes $ERRORS_MAPS_OUT/shell/hatches/game/game.js and .map
		token: "ssh node 'kubectl get secret upload -n errors -o jsonpath={.data.token} | base64 -d'"
	}
}
```

## Use

From a pronto app, once GlitchTip runs (above) and has a project for it:

```sh
<this repo>/bin/pronto-errors .
# write the project and its public key (the run of `metal` printed them) in errors_spec.cue:
#   errors: #Errors & {project: 1, key: "<32 hex digits>", upstream: "https://errors.example.com"}
# add the flag `error_tracking` to flags_spec.cue (default: false where released, local: true at hand)
# list the screens that name their own hatches among _errorsOwnHatches and give each `errors`
./saytw generate && ./saytw lint
```

Until the project and the key are written the reporter does nothing. `generate` writes the reporter's
settings (`shell/hatches/errors/config.js`) and the door's route (`# pronto-errors:begin … :end`
in `docker/Caddyfile`). The key is public by design (every page sends it): it goes in the spec, not in
a secret.

On a host launch the door sends the reports to a stand-in for GlitchTip (`errors/standin.ts`, the
`errors` target), which keeps them in memory: `GET /events` says them as a JSON array, and through the
door `GET /e/api/events`, so a scenario can read what a page reported. Turn the flag on
(`pronto-flags push`) when the project exists; the flag's cases are the app's scenarios that name it.

## Tests

- [`tests.cue`](tests.cue): the spec's output, the reporter's guarantees and the host's files, checked with `cue vet`.
- [`test.nu`](test.nu): the door's route, the generate step, the stand-in (run with deno), the reporter's stack parsing and its records of a screen that fails to open (a fake Navigation API, with and without).

```sh
./saytw --script tools.nu cue vet -c ./errors
./saytw --script tools.nu cue vet -c -t package=check ./errors/export
./saytw --script tools.nu nu errors/test.nu
```
