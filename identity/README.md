# identity

Social sign-in beside the passkey, with no client, secret or cloud console of an app's own.

## What it adds

Two halves:

- **The identity broker** ([`broker/`](broker)), run once by the framework's operator: an OpenID Connect provider in front of the social providers (Google first) and, where the operator configures it, a phone number texted a code.
- **The app side**, configuration alone: `identity_signin.cue` names the providers (`auth.providers`) and puts the broker in each one's place (`auth.provider.<name>`). No code of this plugin runs in the app.

Each app is its own tenant, never merged with another. The subject the broker vouches for is pairwise, so a person is a stranger to every other app. Only what the tenant asks for arrives: `profile` adds the person's name and picture, `email` an e-mail address the provider says it verified; the installer's `scope=` (default `openid profile`) says which. It needs a pronto with `auth.providers`, a mecha whose auth service signs in by OpenID Connect, and an omnishell that draws a provider's way in.

### An app that moves address

A subject is derived from the tenant's origin, so an app served from a new address would see every person as new, with an empty account. The operator keeps them by giving the new origin a sector, the origin its subjects were made under (OpenID's `sector_identifier`): `BROKER_SECTORS=https://new.example=https://old.example`, comma separated, which `metal.nu` sets with `--sectors`. Both sides are bare https origins; a tenant is named once and a sector is never itself mapped. A malformed list stops the broker at start. The old address stays its own sector, so both addresses answer the same subjects while the app moves.

## Use

From a pronto app:

```sh
<this repo>/bin/pronto-identity . frontImage=<registry>/pronto-identity:<version>@sha256:<digest> [providers=<a,b>] [scope=openid,profile,email]
./saytw generate && ./saytw lint
```

`frontImage` is required for a local launch, which runs the broker from the front's image. It has no default: publish your own with [`publish.sh`](publish.sh), which prints it. A refresh keeps the one the app already runs. An app that signs in through a broker elsewhere needs none, and names it instead: `broker=https://… [brokerInternal=<url>]`.

When the broker is local, the plugin writes `pronto/identity.cue` (the crane tool the local targets run, declared so mise's locked mode resolves it). An app that declares the same tool at another version or in struct form gets a CUE conflict at generate.

When the broker is local, after a refresh, run `mise lock github:google/go-containerregistry` in the app (needs network and a GitHub token), then `./saytw setup`.

The operator runs the broker once:

```sh
<this repo>/bin/pronto-identity-broker [env-file]   # default ~/.config/pronto-identity/broker.env
```

Or on a cluster the operator runs (pronto's `envs.Metal`: k3s on a node reached over SSH, behind its Cloudflare Tunnel), with [`metal.nu`](metal.nu):

```sh
<this repo>/bin/pronto-identity-broker metal --ssh <user>@<node> --project <gcp project> --domain id.example.com --google-client-id <id> [--phone-…]
```

`metal` requires `--backup s3://bucket/folder --backup-endpoint https://…` (or an explicit `--no-backup`): the broker's database archives its WAL off the node and takes a nightly base backup ([`common/db_backup.nu`](../common/db_backup.nu), keys in the Secret `identity-broker-db-backup-s3`, put in the namespace first), and the run fails unless the live Cluster holds the backup after the apply.

The flags are long and every deploy needs the same ones, so an operator keeps them in its own repo, as data, and runs `metal` from a small wrapper that passes them (`--secrets <sops file>` for the Secret, the rest the arguments above). Pronto's `services/identity-broker/metal.nu` is one: it fetches this repository at a pinned commit and renders, diffs or applies with the arguments its `tools/machine/broker.cue` holds.

It runs the broker's files on the pinned Deno image from a ConfigMap (no image to build), three replicas in namespace `identity` (a rolling update keeps three answering, a PodDisruptionBudget of two, spread over the nodes where there are several), with a Postgres of its own (`identity-broker-db`, a CloudNativePG cluster whose login is generated in the cluster; the broker reaches it by `DATABASE_URL`), routed by its host through the node's gateway, let out only to DNS, public HTTPS and its database. What it keeps between requests (its one-time codes, the phone's visits, wrong-guess counts and resend waits, and the keys it signs with) is in that database ([`broker/store.ts`](broker/store.ts), PRONTO-371), so any replica can answer any request; the ID-token key and the phone's key (kid: the key's RFC 7638 thumbprint) are made once and shared. Without `DATABASE_URL` (Cloud Run's release, a local broker, the tests) the store is the process's memory and the broker runs as one instance. The tables are created by the broker at start, idempotently. The database's client is postgres.js 3.4.7, vendored as one file ([`common/vendor/`](../common/vendor), linked at `broker/vendor/postgres.js` and shared with the billing broker; `bundle.sh` makes it), so the pod fetches nothing at start. The door probe's spacing stays per replica. Its two secrets are read from the project's Secret Manager with the operator's gcloud and piped into the Secret `identity-broker`, never a file. It ends by asking the broker, through the gateway, for its issuer; pointing the domain at the tunnel is the operator's step.

The env file is never committed. It holds `BROKER_ISSUER`, `BROKER_SECRET` and each provider's client, such as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`. `bin/pronto-identity-hydra` runs the broker on Ory Hydra on the operator's machine instead. The app side is [`host.cue`](host.cue) and [`export/`](export). The [`pronto-identity` skill](../skills/pronto-identity/SKILL.md) covers both halves.

## API keys and the door's account check

For an app on a mecha whose auth service has no `/auth/keys*` or `/auth/door`, [`keys/`](keys) serves them, signing with the stack's secret and reading `mecha_auth.api_key` in place. See [`keys/README.md`](keys/README.md).

## In-app browsers

An ad lands players in Instagram's, Facebook's, Messenger's, TikTok's or LINE's own browser, a webview. Sign-in is a same-tab redirect throughout: the terminal's provider link, the auth service, the broker's page, the provider, and back to the page the reader left. Nothing opens a popup, so it works in a webview. The exception is a provider that refuses webviews outright, as Google does (`403 disallowed_useragent`): a provider marked `refusesWebviews`. For such a provider, a reader whose user agent names a webview ([`broker/core.ts`](broker/core.ts) `webviewOf`) gets an "Open in your browser" page instead of the provider's. On Android it is an `intent://` link to the default browser; on iOS it is the menu's *Open in browser*, or the link to copy. In the reader's own browser the same sign-in starts again at the tenant (`/auth/oidc/<provider>/start`). The app's passkey stays offered in the webview. The local stand-in Google refuses webviews too, so a launch shows the same page (PRONTO-448).

## The phone

A broker whose operator turns the phone on also offers `phone`: the person types a mobile number, is texted a code, and the broker vouches for a pairwise subject derived from that number, as it does for Google's. No claim carries the number. The page is the broker's own ([`broker/phone.ts`](broker/phone.ts), under `/phone`), served behind the same code flow as any provider, so `/authorize`, Hydra's login and the callback are unchanged. Two modes, chosen by `PHONE_OTP`:

- `PHONE_TENANTS` (both modes): the origins that may offer it (`*` for a port). Any other tenant asking for `phone` gets `unauthorized_client`: each sign-in is an SMS the operator pays for.
- `PHONE_ADMIT` (both modes): where the page asks for a code before anything is sent, from the reader's browser. It is the app's own rate limit (per phone, device and network), so the caps count the reader's network.
- `PHONE_RESEND_SECONDS` (default 60) and `PHONE_PATTERN` (E.164 numbers accepted, Brazil's mobiles by default).
- The numbers are written once, in [`phone.cue`](phone.cue): a code's life (`ttl_s` 300), its tries (5), the resend wait (`resend_s` 60), the channels (`whatsapp`, then `sms`), the countries (`BR`) and the caps the gate holds (per number and per network per hour, all sends per day, the day's budget in cents). `cue export ./identity -e phone --out json > broker/phone_spec.json` writes the file the broker reads ([`broker/phone_spec.json`](broker/phone_spec.json)); a unit case fails when the two differ. `PHONE_RESEND_SECONDS` still overrides `resend_s`.
- A number is typed in any of its usual forms and read as one E.164 string before anything uses it (`normalizeE164`: `(011) 91234-5678`, `11 91234-5678`, `55 11 91234-5678` and `+55 11 91234-5678` are one number), so there is one pairwise subject, one resend wait and one count per real number. A number the pattern does not accept, or of a country the spec does not list, gets the same `region` answer as any other refused number.

### `PHONE_OTP=firebase` (the default)

Identity Platform texts the code and the broker takes the Firebase ID token. Nothing changes unless the operator sets `PHONE_OTP=broker`.

- `PHONE_PROJECT`, `PHONE_API_KEY`, `PHONE_APP_ID` (and `PHONE_AUTH_DOMAIN`, default `<project>.firebaseapp.com`): the Firebase Web app's public config. The key must admit the broker's origin as a referrer, and Identity Platform must list it as an authorized domain.
- `PHONE_ADMIT` is also the owner of the project's `beforeSendSms` blocking function, which lets an SMS go only against a code it admitted; the broker adds no SMS path of its own.
- `PHONE_EMULATOR` (`host:port`, a localhost broker only): the Firebase Auth emulator, which sends no SMS and signs unsigned tokens, for a local launch's scenarios.

The subject is derived from the Firebase user, one per number.

### `PHONE_OTP=broker`

The broker issues and checks the codes itself ([`broker/otp.ts`](broker/otp.ts)) and sends the SMS through a pluggable sender. The page loads no Firebase SDK, no gstatic and no reCAPTCHA, and its content security policy names only the broker and the `PHONE_ADMIT` origin. The Firebase settings (`PHONE_PROJECT`, `PHONE_API_KEY`, `PHONE_APP_ID`, `PHONE_AUTH_DOMAIN`, `PHONE_SDK`, `PHONE_EMULATOR`) are refused in this mode, and `PHONE_SMS` and `PHONE_SMS_GATE` in the other, so a mixed-up deployment fails at start.

- The code: six digits from the platform's random source, kept only as a keyed hash bound to the visit and the number (the number itself is in no row, key or wait: the store holds a keyed hash of it, and the page says which number a code is for when it checks it), good five minutes, dead after five wrong tries, one per number every `PHONE_RESEND_SECONDS`. In the broker's store (above), so the counts and the wait hold across replicas; neither the number nor the code is logged.
- `PHONE_SMS` (required): the sender. `standin` is for a localhost broker only: it sends nothing, serves both channels, and a local scenario reads the last code for a number from `GET /phone/fake/codes?phone=<e164>`, which answers `{"code": "123456", "channel": "whatsapp"}` (404 if none), as scenarios read the Firebase emulator's verification codes. A real SMS provider is one entry in `SMS_PROVIDERS` in `otp.ts`: a function that reads its key from the environment and returns `{ send(e164, text) }`; the broker wraps it as the `sms` channel's `OtpSender { channel, send(e164, { code, lang, host }) }`. None is registered yet, and no WhatsApp provider yet (a later change), so a deployment sends by SMS alone, as it did.
- The channels: the first send goes by the first channel in the spec the broker has a sender for (WhatsApp, once one is registered). After the resend wait the page offers *Receive by SMS* (a person's choice: no webhook), which sends the same visit a new code by SMS through the same gate and wait.
- `PHONE_SMS_GATE` (required): the SMS gate, below.
- The subject: HMAC-SHA-256 of the E.164 number under a key HKDF-derived from `BROKER_SECRET`, base64url: stable across restarts, one per number, then the broker's usual pairwise derivation per tenant. Firebase-mode users have different subjects (their Firebase uids): moving a deployment from `firebase` to `broker` signs existing phone users in as new people unless the app maps them.

#### The SMS gate contract

Before each SMS the broker POSTs to `PHONE_SMS_GATE` with `content-type: application/jwt` and the JWT itself as the body, signed RS256 by the key the broker mints at start and publishes at `<issuer>/phone/jwks` (header `kid`; the key changes on a restart, so fetch the set by `kid` and refetch on an unknown one). Claims:

```json
{ "iss": "<broker issuer>", "aud": "<PHONE_SMS_GATE>", "event": "sms", "phone_number": "+5511912345678", "iat": 1700000000, "exp": 1700000060, "jti": "<unique>" }
```

The endpoint verifies the signature against the issuer's jwks, `iss`, `aud` (its own URL), `event` and `exp`, consumes one admission for the number (it may count `jti` once), and answers:

- any `2xx` (body `{}`): send the SMS;
- `403` or `429`: refused, nothing is sent and the page says too many codes were asked for;
- anything else, a timeout (8 s) or no answer: nothing is sent and the page says the SMS sign-in is down. The gate fails closed.

The broker checks the resend wait first, so a number inside it costs the gate nothing.

#### The prove step (`PHONE_PROVE_TENANTS`)

Sign-in never tells a tenant the number. Some apps must know it (a rental's fraud checks), so broker mode has a second capability the operator grants per tenant: `PHONE_PROVE_TENANTS`, origins in `PHONE_TENANTS`' syntax (`*` for a port). Empty or unset, it is off and its routes answer 404. Only listed tenants ever receive a number; a `return` whose origin is not listed is refused by the page, which never redirects there.

The app sends the customer to `<issuer>/phone/prove` with a fragment (never sent to a server): `#phone=<E.164>&state=<s>&return=<url>`. The page cleans its address at once, has the reader confirm the number with a code (the same gate, resend wait and code rules as sign-in; its visit lasts ten minutes) and returns to `return` with `#id_token=<jwt>&state=<s>`, or `#error=cancelled&state=<s>` if the reader goes back. The token is RS256, signed by the key at `<issuer>/phone/jwks` (header `kid`), with:

```json
{ "iss": "<issuer>", "aud": "<return's origin>", "sub": "<the number's HMAC subject>", "phone_number": "+5511912345678", "auth_time": 1700000000, "iat": 1700000000, "exp": 1700000300, "amr": ["sms"], "event": "phone_proof" }
```

The app checks the signature, `iss`, `aud` (its own origin), `exp`, `event` and `state`, then reads `phone_number`. `--phone-prove-tenants` sets it in `release.nu` and `metal.nu`.

`release.nu` and `metal.nu` take `--phone-project`, `--phone-api-key`, `--phone-app-id`, `--phone-admit` and `--phone-tenants` for Firebase mode, and `--phone-otp broker --phone-sms <name> --phone-sms-gate <url>` (with `--phone-admit` and `--phone-tenants`) for broker mode. An app offers it with `providers=google,phone`.

## Google's token exchange through an airlock door (`signin_door`)

On a metal cluster, `metal --airlock` puts mecha's airlock beside the broker (the same pod, ledger and wall as billing's Stripe door: [`common/airlock.nu`](../common/airlock.nu)) and sends Google's token exchange through its door `google`: the broker posts the exchange to `http://identity-broker-airlock:9998/door/google` with the code's own key (`code-<sha256 of the code>`, so one sign-in is one ledger row however often it is made again) and no client secret; the airlock adds the client's credential as `Authorization: Basic` (Google's token endpoint takes `client_secret_basic`), records the call in its ledger, and answers Google's status and body. Only the broker reaches the door's port (NetworkPolicy). The client is the broker's own, and an app's sign-in is the same either way.

- The credential is `GOOGLE_CLIENT_BASIC` in the broker's Secret: base64 of `<client id>:<client secret>`. With `--project`, `metal` makes it from the two; with `--secrets`, the SOPS file holds it beside `GOOGLE_CLIENT_SECRET`.
- `--airlock` alone: the broker holds no `GOOGLE_CLIENT_SECRET` and every exchange goes through the door (`GOOGLE_DOOR`). `GOOGLE_DOOR` with a secret and no `GOOGLE_DOOR_ASKED`, and `GOOGLE_DOOR_ASKED` without both, stop the broker at start.
- `--airlock --door-asked --door-tenants <origins>` (while the flag moves it): the broker keeps its secret and sets `GOOGLE_DOOR_ASKED=1` and `GOOGLE_DOOR_TENANTS` (PHONE_TENANTS' syntax). Only those tenants are asked: every other app on the broker goes straight to Google, unasked, so an app without `signin_door` keeps signing in. When a listed tenant's sign-in begins, the broker asks the tenant's own flagd for the flag `signin_door` (`POST <tenant>/ofrep/v1/evaluate/flags/signin_door`, the tenant as the targeting key; `GOOGLE_DOOR_FLAG` names another flag), seals the answer in the round trip, and exchanges through the door when it is on, straight to Google as before when it is off. A flag that cannot be asked, or that the tenant has not published, is no answer: the sign-in stops with a 503, never picks a way (as billing's door flag); list a tenant in `--door-tenants` only once its push has published the flag. Once it is on for everyone, deploy without `--door-asked`: the broker then holds no Google secret.
- The door probe (`POST <broker>/probe/door`, body `{"tenant": "<origin>"}`, `Authorization: Bearer <the tenant's session token>`) proves the door for one session before its flag reaches everyone. A sign-in asks the flag for no account (the broker knows none when it begins), so a flag on for a flip's testers alone never sends a real sign-in through the door. The probe asks the tenant's flag with the caller's session, at the tenant's door, which names the account from it. Where the flag is on for that session, the probe exchanges a code no one was given through the door. It answers 200 `{door: "credential"}` when Google says `invalid_grant` (the client authenticated, so the airlock added the credential), and 502 `{door: "refused"}` with Google's error otherwise (`invalid_client`: no credential). It answers 409 when the flag is off for the session, 404 for a tenant `--door-tenants` does not list, and 429 within 5 s of the last probe for the tenant. Read-only: the code is refused and no one signs in; each probe is one row in the airlock's ledger. An app's `production` scenario for `signin_door` calls it as its signed-in tester.
- An app declares the flag in its `flags_spec.cue` (`flags: signin_door: {note: "...", default: false, local: true}`) and must route `/ofrep/` to its flagd from its origin, as its door does.

## GitHub

A broker whose operator sets `GITHUB_CLIENT_ID` and `GITHUB_CLIENT_SECRET` also offers `github`. GitHub is OAuth with no ID token, so the broker reads the person from its API and binds the code to the sign-in by PKCE. The subject comes from the account's numeric id; a name and picture go only to a tenant that asked for `profile`, and the primary address only to one that asked for `email`, and only when GitHub verified it. No tenant is told the login name. GitHub verifies an address once, so a person who has since lost it still carries it. It also accepts redirects to subdomains of the callback's host, so give none of the broker's to anyone else.

On a metal cluster: `metal --github-client-id <id>` with `--secrets <sops file>` holding `GITHUB_CLIENT_SECRET`. The OAuth app is the operator's, registered once (GitHub, Settings, Developer settings, OAuth Apps) with the callback `https://<domain>/callback/github`. The Cloud Run `release.nu` and the Hydra front offer no GitHub.

## Facebook (PRONTO-449)

A broker whose operator sets `FACEBOOK_APP_ID`, `FACEBOOK_APP_SECRET` and `FACEBOOK_TENANTS` also offers `facebook`. The person is sent to Meta's dialog by a plain redirect with PKCE (no script, no popup: the in-app browsers of Facebook and Instagram follow it as any browser does, so there is no "open in your browser" detour), comes back with a code, and the broker exchanges it, asks Graph's `/me` who they are with the app-secret proof, and forgets the access token. The tenant learns a pairwise subject made from the app-scoped id (`facebook` is its own provider: no account is joined to a Google one by an address), a name and a picture when it asked for a profile, and never an e-mail: Meta does not say an address is verified, and `public_profile` alone needs no App Review.

- The facts are written once, in [`facebook.cue`](facebook.cue): the Graph version (`v24.0`), Meta's three endpoints, the permission (`public_profile`), the flag (`facebook_signin`), the callback path and the limits. `cue export ./identity -e facebook --out json > identity/broker/facebook_spec.json` writes the file the broker reads; ci fails when it differs, and a case holds the two together. `cue export ./identity -e facebook.console` prints what the owner types into Meta's console.
- Behind a flag: a sign-in asks the tenant's `facebook_signin` (through its `/ofrep/` door, as the airlock's `signin_door` is asked) when it begins. A flag that is off sends the tenant `unauthorized_client`; one that cannot be read, or is not there, shows a "can't continue right now" page: it fails closed, and nothing reaches Meta. A tenant that is not in `FACEBOOK_TENANTS` is refused before the flag is asked (Meta's consent dialog shows one app name, so the operator lists the tenants).
- A half-set configuration stops the broker at start: an app id without its secret or its tenants, or a secret that is not 32 hex characters. The secret is the broker's, from a SOPS file applied by the release, never a plain value in a file or a command line.
- The cases: [`tests/unit/facebook.cue`](../tests/unit/facebook.cue) (suite `identity`), against a stand-in for Meta that checks the secret, the verifier and the proof as Meta does.
- Meta's two server callbacks: `POST /facebook/deauthorize` (answers 200 to a signed request, keeps nothing of the person) and `POST /facebook/data-deletion` (records the request for 90 days as the pairwise subject of each listed tenant, never Facebook's id, and answers `{url, confirmation_code}`); `GET /facebook/deletion?code=` is the status page that answer links to, showing no one's data. A request is believed only when its `signed_request` HMAC verifies under the app secret (constant time), names HMAC-SHA256 and a plain id, is issued within the last week (and not ahead of the clock), and is under 8 KB (the body is read no further than that: a bigger one is a 413); a request is used once (the payload the signature covers is claimed, so Meta's retry gets the same confirmation code and adds no record, and a deauthorize request is refused at the deletion callback); one new deletion request per person a minute. A tenant hook that is told of each deletion is a follow-up.
- Deployment on the node: `metal.nu --facebook-app-id <id> --facebook-tenants <origins>` with `--secrets <sops file>`: the id and the tenants are plain env, and `FACEBOOK_APP_SECRET` is a key of the Secret in that SOPS file (never in Secret Manager's names, never a plain value). The Cloud Run `release.nu` offers no Facebook.

### What the owner does in Meta's developer console

The values come from `cue export ./identity -e facebook.console` (`domain` and `site` are the operator's).

1. developers.facebook.com/apps → **Create app**. Name: the app's (the consent dialog shows it; for Bonk Chess, "Bonk Chess"). Use case: **Authenticate and request data from users with Facebook Login** (classic, not Login for Business). A business portfolio is optional (Meta did not require one for Bonk Chess). A new app, not an ads one.
2. **Facebook Login → Permissions**: only `public_profile`. Do not add `email`.
3. **Facebook Login → Settings**: Client OAuth login **On**, Web OAuth login **On**, Enforce HTTPS **On**, Use Strict Mode for redirect URIs **On**, Login with the JavaScript SDK **Off**, Login from devices **Off**, Embedded browser OAuth login **Off** if it can be (the broker's redirect is an ordinary https one, so it does not need the embedded-browser redirect; **On** does this flow no harm, and Bonk Chess's app has it On). **Valid OAuth Redirect URIs**: `https://<domain>/callback/facebook`. (The **Deauthorize callback URL**, `https://<domain>/facebook/deauthorize`, is set once this broker is deployed with Facebook; it may stay empty until then. **User data deletion**: either the **callback** `https://<domain>/facebook/data-deletion` or an **instructions URL**: Bonk Chess's app uses the instructions URL `<site>/privacy`, which then has to say how a person asks for their data to be deleted.)
4. **App settings → Basic**: App Domains `<domain>` and the site's host; Privacy Policy URL `<site>/privacy`; Terms of Service URL `<site>/terms`; Category **Games**; an icon of 1024×1024; **Add platform → Website** with the site URL; Save.
5. **App settings → Advanced**: Require App Secret **On**.
6. **App roles → Roles**: add yourself and one tester account (Development mode).
7. Give the operator the **App ID** (it is public). The **App Secret** is never pasted in chat: Show it, copy it, and the operator pipes it from the clipboard into the SOPS file (`tools/secrets/import.nu`).
8. **Business Settings → Security Center → Business verification**: finish it if the dashboard asks for it before going Live.
9. Once deployed, the tester signs in from inside Instagram and Facebook on Android and iOS; then **App Mode: Live**. No App Review is needed for `public_profile` alone. The return from Meta's dialog may open another browser on some Android builds (the broker's state cookie then does not follow): check it on a device before the flag is flipped.
10. Every year: complete the **Data Use Checkup** when the dashboard asks.

## Tests

- [`tests.cue`](tests.cue): the exported declaration, checked with `cue vet`.
- The phone's cases: [`tests/unit/phone.cue`](../tests/unit/phone.cue) (suite `identity`); Facebook's: [`tests/unit/facebook.cue`](../tests/unit/facebook.cue).
- Deno tests: [`oidc_test.ts`](oidc_test.ts), [`broker/`](broker) (`core_test.ts`, `broker_test.ts`) and [`hydra/`](hydra).

```sh
./saytw --script tools.nu cue vet -c ./identity
./saytw --script tools.nu cue vet -c -t package=check -t broker=https://id.example.com ./identity/export
deno test --no-config --allow-net --allow-read --allow-env identity/oidc_test.ts identity/broker
```
