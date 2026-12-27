# billing

Paid plans for a pronto app, with no Stripe account, key or dashboard of the app's own.

## What it adds

Two halves:

- **The billing broker** ([`broker/`](broker)), run once by the framework's operator in front of the one Stripe platform account. It signs entitlements (ES256 JWTs) and pushes them to each app.
- **The app side**: the plans the app sells, a `Subscription` table only the database writes, and a small service ([`service.ts`](service.ts)) beside the door. The service takes the broker's entitlements into the table and sends an account to Checkout or to Stripe's portal. The paid feature's gate is the app's own, read from that table.

Each app is its own tenant, named by its origin. Its author is paid out through a Stripe connected account. The wire protocol and payouts are in [docs/stripe.md](../docs/stripe.md) and [docs/billing-payouts.md](../docs/billing-payouts.md).

## Use

Say it in a sentence through the [`pronto-intents` skill](../skills/pronto-intents/SKILL.md), or run the intent:

```sh
<this repo>/bin/pronto connect stripe <app-dir>
```

By hand, from a pronto app:

```sh
deno run <this repo>/billing/owner.ts new                    # the author's secret, and its hash
<this repo>/bin/pronto-billing <app-dir> <hash>  # writes billing_plugin.cue and the rest
# say what the app sells in billing_spec.cue
./saytw generate && ./saytw lint
```

An app may offer an opt-in free trial of some plans (`billing.trial` in `billing_spec.cue`, behind `_billingTrialFlag`): [docs/stripe.md](../docs/stripe.md#free-trial) says how it stays safe. Its tables and functions are the `_billingTrialMigration`, named by the app after the grants'; the trial's tickets are the `_billingTrialTicketMigration`, named after it (an applied migration is never edited, PRONTO-2395).

Known limit of the grants (PRONTO-5077): each copy of the service reads the flag `billing_grants` every minute from a flag server, and the servers catch up on a push at their own pace (within `flagsLive.syncSec`, 180 s by default). Until they agree, a grant taken away can come back, written again by a copy that read a server not yet updated. That copy takes it away again at its next read of an updated server; if it stops before then, the grant stays until another copy starts or the grants change.

The operator runs the broker with `bin/pronto-billing-broker` (`keygen`, `webhook`, `release`, `metal`). `metal` puts it on a cluster the operator runs (pronto's `envs.Metal`), in the shape [`identity/metal.nu`](../identity/metal.nu) gives the identity broker: [`metal.nu`](metal.nu) runs the broker's files on the pinned Deno image from a ConfigMap, three replicas in namespace `billing` (a rolling update keeps three answering, a PodDisruptionBudget of two, spread over the nodes where there are several; the airlock beside them stays one pod, its ledger on its volume), routed by its host through the node's gateway, let out only to DNS, public HTTPS and the airlock's door. The airlock is always beside it (PRONTO-270): it holds the Stripe keys, a door each (`stripe`, `stripe-sandbox`), and the broker holds none and reaches Stripe only through it (but while `--door-asked` moves the node, PRONTO-218). Its secrets go from the project's Secret Manager into the Secret `billing-broker` through ssh, never a file, and it ends by checking that the node's broker signs with the key the domain's broker publishes. What it keeps between requests (the lock on an account while its Checkout opens, the entitlements' `ver`, its limits, the Stripe events it delivered, the tenants with no payouts account yet) is in a Postgres of its own, `billing-broker-db` (CloudNativePG, [`common/broker_db.nu`](../common/broker_db.nu), as the identity broker's), which the release brings up before it replaces the broker, then applies [`broker/schema.sql`](broker/schema.sql) to it (the broker's tables, add-only and idempotent, declared once as `SCHEMA` in `store.ts` and emitted by `schema_gen.ts`; the broker makes no tables and stops at start, naming what is missing, if they are not there; the schema is never an app's migration, whose roles would reach it); [`broker/store.ts`](broker/store.ts) keeps the same in memory where there is no `DATABASE_URL`. `metal` requires `--backup s3://bucket/folder --backup-endpoint https://…` (or an explicit `--no-backup`): the database archives its WAL off the node and takes a nightly base backup ([`common/db_backup.nu`](../common/db_backup.nu), keys in the Secret `billing-broker-db-backup-s3`, put in the namespace first), and the run fails unless the live Cluster holds the backup after the apply. Pointing the domain at the tunnel is the operator's step. `metal` sets `BILLING_TUNNEL_ADDRESS=1`: the broker keys its per-client limits on the `cf-connecting-ip` the tunnel sets (an IPv6 address by its /64), and a broker without it on the last `X-Forwarded-For` entry or the connection's address; an app\'s service takes the same setting. Set it to `1` only where every request arrives through the Cloudflare tunnel; any other value, empty or unset is off. With it on the per-address allowances are 60 a minute (checkout, probe, App Store transaction) and 180 (trial); off, 20 and 60. Without `STRIPE_SECRET_KEY` on a localhost issuer, a stand-in for Stripe takes payments, reached through its own door at `STRIPE_DOOR` as the node's broker reaches Stripe through the airlock's. Config: the plans, the owner's hash and the broker's address in `billing_spec.cue`; the broker's env file. The files written and the endpoints are in the [root README](../README.md#pronto-billing).

## Grace for a late renewal

A notice says whether the plan **renews**: true only when the subscription with the longest end is active (or a trial that will charge) and not set to end by any of Stripe's ways (`cancel_at_period_end`, a `cancel_at` not past the period's end, collection paused, a schedule). The app's `billing.graceHours` (default 0: nothing changes) and `billing.graceFlag` hold a plan that renews for that many hours past its end while the renewal's notice has not arrived. `billing_entitle` stores `renews` and `holds_until` beside `through`; `billing.holds(subscription)` is the one place that says whether a row holds its plan, reading `holds_until` only while the flag is on and a flag that cannot be read is off. `through` stays the true end: show it, never `holds_until`. A newer notice replaces the row, so a cancellation or a failed payment ends the plan at once; a plan set to end, cancelled, past due, from the App Store or granted gets none; a notice with no `renews` (an older broker) gets none. An app that refreshes the plugin from before the grace names its migration (`_billingGraceMigration`, after its latest, in its billing_spec.cue) and may set `billing.graceHours` and `billing.graceFlag`; with none set nothing changes. Known limits: a payment refunded while the plan is left running looks like a plan that renews (the broker's key cannot read payments); a cancellation that arrives while a push is on its way is corrected only by its own later event, because the webhook's re-check compares the plan's end and state, not `renews`; and a trial with no card that Stripe will cancel at its end still reads as renewing (the broker's checkout always asks for a card).

## Tests

Deno tests next to the code: [`service_test.ts`](service_test.ts), [`install_test.ts`](install_test.ts) and [`broker/`](broker) (`core_test.ts`, `broker_test.ts`). [`broker/trial_sandbox.ts`](broker/trial_sandbox.ts) is not run by them: it checks the stand-in's trials against Stripe's sandbox, by an operator with a test key.

```sh
deno lint --no-config billing && deno test --no-config --allow-net --allow-read --allow-write --allow-run --allow-env billing
```
