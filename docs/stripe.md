# Stripe: paid plans through pronto-billing

A pronto app sells plans through Stripe without holding a Stripe account, key or dashboard of
its own. One **billing broker**, run by the operator, sits in front of the one Stripe platform
account. Each app is a tenant of it, and its author is paid out through a Stripe connected
account (Express), the platform keeping `BILLING_FEE_PERCENT`.

The code is the `pronto-billing` plugin (`billing/`, described in
[README.md](../README.md#pronto-billing)). There is no shared broker and no default one: whoever
sells runs their own ([Running it](#running-it)) and names it in the app's `release.cue`.

## The parts

```
 page ──/billing/*──► billing service (sidecar, in the app) ──► billing broker ──► Stripe
                           │  ▲                                     │
                           │  └──── POST /billing/events (ES256 JWT) ┘
                           ▼
                 Postgres: subscription table, written only through billing_entitle
                           ▲
                 a paid feature's gate reads it, in the database
```

| Part | Where | What it does |
| --- | --- | --- |
| Billing broker | `billing/broker/` (`main.ts`, `core.ts`, `stripe.ts`, `fake.ts`); one per operator | Talks to Stripe: onboarding, Checkout, the customer portal, webhooks. Keeps no database: tenants, accounts and plans ride Stripe's metadata |
| Billing service | `billing/service.ts`, copied into the app's `billing/`; runs beside the door | Sends an account to Checkout or the portal, and takes the broker's entitlements into the database. Holds no secret |
| `Subscription` table and migration | `billing_plugin.cue` in the app (`billing_01`, named by the app, e.g. `16_billing`) | One row per account and plan. Sessions cannot write it; only `billing_entitle`, called as the service, can |
| Plans | `billing_spec.cue` in the app; served at `<origin>/.well-known/pronto-billing.json` | What the app sells, its prices in minor units, and the hash of the owner's secret |
| The gate | the app's own migration | A paid feature checks the session's `subscription` row in SQL: `active` and `through > now()` |

## How a purchase flows

1. The page asks the service for a checkout. The service calls the broker's
   `POST /checkout {tenant, account, plan, currency?, locale?, return?}`.
2. The broker reads the tenant's plans from its origin's `/.well-known/pronto-billing.json`,
   closes any checkout the account left open, and returns a Stripe Checkout URL.
3. The account pays on Stripe.
4. Stripe's webhook reaches the broker at `/stripe`. The broker reads the account's
   subscriptions to the plan again from Stripe and pushes an entitlement to the tenant:
   `POST <origin>/billing/events`, an ES256 JWT with audience the tenant and
   `{sub, plan, status: active|lapsed, through, manage, ver}`.
5. The service checks the JWT against the broker's `/jwks` (`billing/entitlement.ts`) and calls
   `billing_entitle`, which writes the `subscription` row. `ver` orders pushes, so an older one
   never overwrites a newer one.
6. The broker answers Stripe's webhook only once the tenant has taken the push, so Stripe's
   retries redeliver what a tenant missed.
   A live tenant's refusal (a 4xx) is never final: it is answered 502 and alerted until the tenant takes it. A sandbox
   tenant is an app's preview, taken down when its run ends: its 404 or 410 means it is gone for good, so that event is
   answered 200 and remembered (a warning, no alert), or Stripe's sandbox endpoint would fail on every event of a
   removed preview until Stripe disables it.

Managing or cancelling goes through `POST /portal {tenant, account, manage, return?}`, with the
`manage` token the tenant was given. `POST /resync` reads an account's entitlement again for a
tenant that missed a push.

A plan whose price changes is sold at a new Stripe price; existing subscriptions keep theirs.
The broker runs as a single instance, since `ver` is its clock.

## Free trial

An app may let an account choose a free trial of a plan: `billing.trial: {months: 3, plans: ["plus"], remindDays: 7}` in
`billing_spec.cue`, published in the document. Charging starts the day the trial ends, unless the
account cancelled before. Nothing is a trial unless the account asked: the page shows the price,
the date it is charged and how to cancel, beside an unticked box, and the service takes only
`consent: true`. The consent row (price, date, the text shown) is what the broker opens Checkout
from; Brazilian consumer law (CDC arts. 6 III, 39 III, 49; Decreto 7.962/2013) asks for exactly
that, and for cancelling in the same place it was bought.

- **Fails closed.** A trial uses routes of its own, never a parameter on `/checkout`, which an
  old broker would ignore and charge today. An old broker answers 404 to `/trial/*` and no trial
  is offered.
- **A ticket, not a request.** A trial spends the account's one trial and is free, so it is not
  something anyone may ask of the public broker. The tenant mints a single-use ticket (the
  service, for a signed-in account, with the flag on and no plan held) and the broker takes the
  consent back from `POST <origin>/billing/trial/consent {account, ticket}` before it does
  anything: `/trial/offer {tenant, account, ticket, currency?}` answers `{eligible, why?: "used",
  offers: [{plan, name, amount, currency, interval, months, charges_at}]}`, and `/trial/checkout
  {tenant, account, ticket, locale?, return?}` opens Checkout. The broker checks the consent
  against the document (the amount is the plan's price in that currency; the date is `months`
  calendar months on, within a day): a page left stale is a `409 {error: "stale"}` and refreshes
  its offer. Stripe gets the consented date as `subscription_data.trial_end`, with
  `payment_method_collection: "always"` and `trial_settings.end_behavior.missing_payment_method:
  "cancel"`.
- **One trial an account**, twice over. The tenant's `billing.trial` row has a state once Stripe
  confirms the trial; and the broker refuses (`409 {error: "used"}`) any account that holds, or
  ever held, a subscription of that tenant in any status but `incomplete`/`incomplete_expired`.
  An account holding any plan now (paid or granted) is refused by the service.
- **A failed first charge ends the trial.** When a trial's first invoice is not paid (the
  subscription is `past_due`/`unpaid`, `metadata.trial` is `1` and `current_period_start` is
  `trial_end`) the broker marks `trial_failed` and cancels the subscription at once: no dunning,
  no surprise charge, whatever the dashboard's retry settings. It cancels only that first
  charge, once; a later renewal's failure is Stripe's ordinary dunning. Its failed first invoice is voided
  first (one paid since means the charge recovered, and the trial stands). A Stripe error answers
  the webhook 502, so Stripe sends it again; a 403 on the invoice calls (a key without Invoices
  access) is logged and the cancel goes on, since Stripe stops collecting on a cancelled
  subscription. Two trials that raced past the broker's per-account lock are settled when the
  newer's `customer.subscription.created` arrives: it is cancelled at once, marked
  `trial_duplicate`, and the older stands.
- **The state reaches the app** as the entitlement's optional `trial: {state, amount, currency,
  charges_at}` claim (`running`, `cancelled`, `converted`, `ended`, `failed`), which the service
  writes to `billing.trial` (`billing_trial_state`) after `billing_entitle`. `status` and
  `through` mean what they meant: a trialing subscription holds the plan through the trial's end.
- **Behind a flag.** `_billingTrialFlag: "free_trial"` in `billing_spec.cue` makes the service
  evaluate that flag per account (OFREP, `targetingKey` the account; it needs `_billingFlags`,
  and flagd asked directly, a flagd's address or `"mesh"`, for a flag that names accounts: the
  door's `/ofrep/` takes the account from a session, and the broker's consent check has none);
  false, unreachable or erroring is off, and off answers 404 on `/billing/trial`,
  `/billing/trial/checkout` and `/billing/trial/consent`. A document with a trial and no flag
  configured is on.
- **Reminder.** Stripe can mail a reminder 7 days before a trial ends (Dashboard, Settings,
  Billing, "Subscriptions and emails", a link to a Stripe-hosted page), but not from a sandbox.
  That setting is the operator's to turn on in live; the app reminds in its own pages from
  `remindDays` meanwhile.

The broker's Stripe key needs, for trials, Subscriptions write (the cancel and its marks) and
Invoices read and write (to void). The trial is at most 23 months, so that its date plus the
broker's one-day tolerance stays inside Stripe's 730 days. Rolling the broker back to an old one
leaves `trial=1` subscriptions to ordinary dunning: it does not know to cancel a failed first charge.

Release order: the broker first (an old one offers nothing, which is safe), then the app with
the trial in its document and the new service and migration, then the flag. The webhook endpoint
needs no new event types. The stand-in has the trial too (`do=trial_paid`, `trial_fail`,
`trial_week`, `cancel_end` in its portal; `data-status` and `data-charges` on each row), and
`billing/broker/trial_sandbox.ts` checks it against Stripe's sandbox with test clocks
(`STRIPE_SECRET_KEY=sk_test_... deno run --allow-net --allow-env billing/broker/trial_sandbox.ts`;
it refuses any other key and cleans up after itself).

## The App Store

An iOS app can sell the same plans through StoreKit, and the broker turns what Apple says into the same entitlement
a tenant takes from a Stripe subscription (PRONTO-1435). It is off until the operator sets `APPSTORE_APPS`; with it
unset `/appstore` and `/appstore/transaction` are no endpoints (404) and nothing else changes.

| Setting | What |
| --- | --- |
| `APPSTORE_APPS` | JSON list: `{"bundleId", "tenant", "products": {"<product id>": "<plan id>"}, "sandbox": false}`. The operator ties a bundle id to the tenant it answers for; a tenant cannot claim another's. `sandbox: true` counts sandbox purchases (a rehearsal or TestFlight app), never on a live app. |
| `APPSTORE_ROOTS` | Apple's root certificate(s), PEM: the public "Apple Root CA - G3" from apple.com/certificateauthority. A chain ends only there. |
| `APPSTORE_ISSUER_ID`, `APPSTORE_KEY_ID`, `APPSTORE_KEY` | An App Store Server API key (App Store Connect, Integrations): its issuer id, key id and the `.p8` PEM, kept as the other broker secrets are (SOPS). |

- `POST /appstore/transaction` `{tenant, account, transaction}`: the signed transaction a player's device sends after a purchase.
- `POST /appstore`: Apple's App Store Server Notifications v2 (`signedPayload`); set it as the app's production and sandbox URL.

Nothing a client says is believed. Signed data is checked as Apple's (ES256, the `x5c` chain valid now and ending at a pinned
root, the leaf no CA and every certificate above it one with its pathLenConstraint held, and Apple's two extensions on the intermediate and the leaf, found by their extension id and never by searching the certificate's bytes), then must name a bundle the operator tied to the tenant, an
environment that counts, a product that is a plan, and the account: the iOS host sets `appAccountToken` to the account's uuid
at purchase, and a purchase for another account is refused. It is then only a pointer: the subscription is **read again from
Apple's Server API** (as a Stripe event is read again from Stripe), so a replayed, reordered or forged message only makes the
broker ask Apple. A transaction already taken is refused (409 `replayed`); a notification (renew, expire, refund, revoke and
the like) is taken once by its `notificationUUID`. A subscription holds the plan while Apple's status for it is active and the
transaction is neither revoked nor ended, or while it is in its **grace period** (status 4: Apple is still trying to charge a paying
player), through the `gracePeriodExpiresDate` of its `signedRenewalInfo`, which is verified like any signed data; with no end
there, a grace holds nothing. Billing retry, expired and revoked hold nothing. What Apple held for the account is kept (`appstore held`, in the store) so a Stripe event for the same
account does not lapse it, and the entitlement pushed is the later end of the two. Gold (consumables) is not sold through it yet.

Startup refuses what would be unsafe: a half-set configuration, an `APPSTORE_KEY` that is not a P-256 `.p8`, and an app with `sandbox: true`
whose tenant is not served by the sandbox broker: `BILLING_SANDBOX_TENANTS` must match it, and the broker must start a sandbox
(`STRIPE_SANDBOX_SECRET_KEY`, or `STRIPE_DOOR` with the tenants). A pattern alone serves its tenants live. Only the test harness
skips this, on a localhost issuer with `BILLING_UNDER_TEST=1`; on any other issuer that variable changes nothing. A local broker with a `sandbox: true` app therefore needs `BILLING_UNDER_TEST=1` or a real sandbox.

## Security model

- **Secrets stay with the operator.** The Stripe key, the webhook secret, the broker's signing
  key and `BROKER_SECRET` live only with the broker (on Cloud Run, in Secret Manager). Apps hold
  none.
- **The database is the gate.** No page can grant a plan: sessions' writes to
  `subscription` are refused by a trigger, and a feature's check runs in SQL under the session's
  identity, and raises the app's own refusal without an active row. Only the service writes it, through two functions: `billing_entitle`, with an
  entitlement the broker signed, and `billing_grant`, with the author's grants.
- **Grants are the author's, and public.** `billing.grants` in `billing_spec.cue` gives an
  account a plan free through a day. With pronto-flags it is the flag `billing_grants`, which
  `pronto-flags push` changes with no deploy and the service reads every minute; like any flag,
  anyone can read it at `/ofrep/`. A grant's row has `ver` 0, so a payment always outranks it.
- **Payouts need the author's secret.** `billing_spec.cue` publishes only the hash of the owner's
  secret. Onboarding (`billing/owner.ts onboard`) needs the secret itself, so neither a stranger
  racing the author through Stripe's onboarding nor a copied `pronto-billing.json` attaches a
  bank account to an origin.

## Running it

### On a developer's machine

`launch@local` and `integrate@local` run the broker beside the app. Without
`STRIPE_SECRET_KEY`, on a localhost issuer, it uses a stand-in for Stripe at `/fake/stripe`:
payouts set up at a press, a checkout that pays, and a portal that cancels, renews or fails the
next payment. The stand-in listens on 127.0.0.1 only and refuses to run with a real signing key.

The broker reaches the stand-in as it reaches Stripe on the node: through a door (PRONTO-270). The
stand-in serves the airlock's door contract at `STRIPE_DOOR` (the broker's own address):
`POST /door/stripe` and `/door/stripe-sandbox` take `{key, sinkKey?, method, path, body?,
contentType?, headers?}` and answer Stripe's `{status, body}`, keeping each call in a ledger under
its key, which a replayed key answers from (`replayed: true`) and another call under it is refused
(409). So the stand-in runs the code path the node's broker runs; the direct path, with the broker's
own key, is left only while Bonk Chess's `stripe_door` flag moves the node (PRONTO-218), and leaves
with it.

An app's own browser test can use it end to end: an account is offered the plan, subscribes,
uses the paid feature, cancels, and is refused it by the database.

### The operator's broker

```sh
bin/pronto-billing-broker keygen      # BILLING_SIGNING_KEY, into the env file
bin/pronto-billing-broker webhook     # STRIPE_WEBHOOK_SECRET, once per platform account
bin/pronto-billing-broker [env-file]  # run it (default ~/.config/pronto-billing/broker.env)
```

Or on Cloud Run, at its own domain. The Stripe key is stored by the operator first and never
passed through the release:

```sh
read -rs S; printf '%s' "$S" | gcloud secrets create billing-broker-stripe-key --project P --data-file=-
bin/pronto-billing-broker release --project P --domain billing.example.com [--fee N]
```

The release creates `BROKER_SECRET` and `BILLING_SIGNING_KEY` and registers Stripe's webhook for
`https://<domain>/stripe`. After switching from a test key to a live one, `--webhook` registers
it again. The domain's DNS records are the operator's to add.

### Adding billing to an app

```sh
deno run billing/owner.ts new                # the author's secret, and its hash
bin/pronto-billing <app-dir> <hash>           # writes the app's files
# say what the app sells in billing_spec.cue, and gate the paid feature in a migration
./saytw generate && ./saytw lint
PRONTO_BILLING_OWNER=<secret> deno run --allow-net --allow-env billing/owner.ts onboard <broker> <origin> <email>
```

A gcp release runs the service as a sidecar (`sidecars: billing: {port: 8688}` in
`release.cue`) and points it at the operator's broker with `BILLING_BROKER` and
`BILLING_BROKER_INTERNAL`; `connect stripe` writes them from `--broker`, once.

### The broker's Stripe key

A restricted key will do: customers, products, prices, Checkout, the portal and webhooks to
write; subscriptions and accounts to read. Account Links, and Recipient and Merchant
Configuration (Accounts v2), go to Write to onboard an author: without Merchant and Recipient
Configuration at Write, every checkout fails with a 403 on an `rconf_` object.
