# Issue 4 — booking submission protection (review branch)

**Not approved for deployment.** This changes public booking entrypoints and must
be tested against an isolated Supabase and a staging website before merging,
applying any production migration or releasing the website. The rest of the
marketplace continues to use the existing public Supabase client and RLS.

## Behavior

- A guest may still request a listing, room, transfer or excursion/package
  without signing in. My Baa Trip retains its existing signed-in traveler
  requirement. A supplied bearer token is verified through Supabase Auth;
  an invalid token is rejected, not silently treated as guest. A browser cannot
  provide the actor ID. Operator/administrator authorization is unchanged.
- One Turnstile challenge authorizes the complete submission: one listing or
  up to 10 selected, not-yet-requested trip services. The server validates
  success, hostname, and `booking` action. No CAPTCHA token is persisted or
  sent to individual operators.
- The four old creation RPCs (including the legacy package RPC) and direct
  inserts into booking enquiries are unavailable to anon/authenticated roles.
  The new gateway RPCs are executable only by the trusted service role.
- The temporary, server-verified ticket is bound to the verified account
  (or guest), high-entropy request key, operation and payload hash. It lasts
  ten minutes. The booking transaction locks the journal row, preserves
  existing ownership and price/inventory validations, and commits the complete
  batch plus a minimal response as one transaction. If any item fails, all
  writes roll back; a retry with the same key can use the verified ticket.
  Lost responses return the journal result rather than creating duplicates.
  If authorization itself failed or expired, a fresh security check is needed.
  The client stores only the request UUID and hash; repeat with unchanged
  booking details following an uncertain network error.
- Durable SQL quotas count attempts before CAPTCHA verification: 60 per
  IP network per ten-minute fixed window, six per verified account or
  *IP + normalized guest email* per hour. A guest email is never a global
  blocking key, and signed-in users do not depend on the guest email quota.
  IPv6 addresses are grouped by /64. HMAC digests, not raw email/IP, are kept
  in buckets. Invalid CAPTCHA attempts also count. Fixed windows can allow
  short boundary bursts; shared networks can share an IP limit. HTTP 429
  includes Retry-After and a clear try-again-later message. Settings are
  configurable by a database administrator in the singleton
  `private.booking_gateway_rate_config` row; no browser or service role can
  change them. Adjust `ip_attempts_per_10_minutes`, `account_attempts_per_hour`
  and `guest_pair_attempts_per_hour` independently after staging traffic tests.
  Keep the shared-IP quota much larger than each individual quota; the Worker
  ingress limit is also configurable in wrangler.toml. Shared-network abuse
  can still exhaust the high IP ceiling; no email-only key is used.
- A Cloudflare Worker provides authenticated ingress and a supplementary
  60 requests/minute per IP network per Cloudflare location, including
  lookups and retries. The Edge Function rejects calls missing the
  server-to-server secret. A direct caller cannot select its own IP by
  injecting x-forwarded-for. Do not permit untrusted same-zone Workers to
  call the ingress; Cloudflare may allow same-zone subrequests to change
  CF-Connecting-IP. Configure the trusted ingress topology and verify
  spoof resistance before release.

## Staging-only setup

1. Create/identify a separate Supabase staging project and staging operator,
   administrator and traveler fixtures. Review the migration history and
   apply all seven branch migrations in filename order to **staging only**.
   Gateway migration is `20270101000400_booking_gateway.sql`; follow it with
   `20270101000500_maldives_advance_notice.sql` and
   `20270101000600_booking_gateway_rate_config.sql` and
   `20270101000700_booking_gateway_cleanup.sql`. The old RPCs stop
   accepting browser calls when it applies, so do not apply it to production
   independently of the matching frontend and gateway.
2. Create a Turnstile widget with the staging site's hostname, record its
   public site key and server secret. See [server validation](https://developers.cloudflare.com/turnstile/get-started/server-side-validation/).
   Use a real staging widget to verify hostname/action; provider test keys
   may use a different hostname/action and do not prove production behavior.
3. In the staging Edge Function secret store set `TURNSTILE_SECRET_KEY`,
   `TURNSTILE_ALLOWED_HOSTNAMES` (comma-separated exact site hostnames),
   `BOOKING_RATE_LIMIT_SECRET` and `BOOKING_PROXY_SECRET` (two different,
   securely generated random secrets, at least 32 characters each).
   Supabase supplies the server-only `SUPABASE_SERVICE_ROLE_KEY`,
   `SUPABASE_ANON_KEY` and `SUPABASE_URL` to its Edge runtime; never put a
   privileged key in the static site, a commit, or the Worker. Check those
   environment values exist in the staging runtime. Never reuse production
   secrets.
4. Deploy the staging `booking-gateway` Edge Function with its per-function
   `verify_jwt = false` setting (it verifies every supplied user JWT and checks
   the authenticated ingress secret). Confirm the project ref is staging:
   `supabase functions deploy booking-gateway --project-ref STAGING_REF --no-verify-jwt`.
5. Provision the staging Worker from `edge/booking-proxy/`; choose a unique
   Worker name and unused rate-limiter namespace in your Cloudflare account.
   Configure `BOOKING_GATEWAY_URL` to the exact staging Supabase function URL,
   `BOOKING_ALLOWED_ORIGINS` to the staging website origin(s), and
   `BOOKING_PROXY_SECRET` using the Worker secret store (same value as the
   staging function). The rate-limiter binding is required. See the
   [Cloudflare rate-limit binding](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/)
   and [visitor header trust guidance](https://developers.cloudflare.com/fundamentals/reference/http-headers/).
   Deploy only to a staging hostname or isolated workers.dev URL.
6. Set the **public frontend** build values `BOOKING_GATEWAY_URL` to the
   Worker HTTPS URL (not the Supabase function), `TURNSTILE_SITE_KEY` to the
   public staging widget key, plus staging `SUPABASE_URL`, `SUPABASE_ANON_KEY`
   and `SITE_URL`. Generate config via `npm run config` for local QA or
   `npm run build` for a staging build. Do not put the proxy secret,
   CAPTCHA server secret, rate-limit key, or service-role key in config.js.
7. Run `npm run test:booking-gateway`, `npm run test:browser:booking-gateway` (isolated mock browser), `npm run check`, `npm test`, public,
   facilities and marketplace browser suites, followed by
   `supabase/tests/booking_gateway_staging.sql` and the existing rollback
   scripts using only dedicated staging QA fixtures. Verify actual Auth,
   Turnstile, ingress and transaction behavior, not just the mocks.

## Required release checks (not production-authorized)

- Guest and signed-in single service bookings, including room, excursion,
  package pickup/drop-off, transfer, optional extras and rate plans; verify
  ownership and price snapshots. Direct anon and authenticated RPC calls and
  direct inserts must fail without creating a record. Test direct gateway
  invocation without the proxy secret.
- Signed-in traveler with 1 and 10 selected services; 11 rejected without
  creating records. Verify a different user cannot access/submit the trip.
  First service valid, second fails, entire trip rollback and same-key retry.
- Drop the response after a successful booking; resend same key/payload and
  verify exactly one booking per service. Race two same-key submissions as
  staging-only concurrency test, inspect rows and inventory. Retry invalid,
  expired and already-used CAPTCHA tokens; wrong hostname, wrong action,
  forged Auth JWT, spoofed IP/secret headers. Confirm 429 and Retry-After,
  victim email from a different IP remains usable, and explicit missing
  configuration fails closed.
- Verify dialog keyboard focus/cancel, mobile widths, success/error/slow
  network behavior, and no contacts/tokens/secrets in browser or app logs.
- Migration 20270101000700 schedules cleanup hourly at minute 17. It deletes
  rate buckets older than 48 hours and unfinished tickets expired for over one
  hour, in batches of at most 10,000 each; it skips rows locked by active
  transactions. Completed keys are never deleted. Verify the cron job and
  run `supabase/tests/booking_gateway_cleanup_rollback.sql` on local/staging.
  Do not delete completed idempotency keys while retries may still occur;
  determine retention with privacy/business requirements before release.
  Never run broad deletes against production from a QA session.
- Review the branch, staging results and coordinated rollout/rollback plan
  before asking for express approval to merge or deploy. If rolling back,
  restore matching frontend/permissions together only with explicit approval;
  reopening unprotected booking RPCs reintroduces the original issue.

## Current verification boundary

The standalone regression script exercises the actual gateway handler with
mock Auth, CAPTCHA and SQL dependencies; its mock does not execute PostgreSQL
or Cloudflare. The SQL rollback fixture exercises permissions, quota logic,
guest and authenticated booking, cancellation, pricing and payment/trip
rollback when run in an isolated seeded database. Live Turnstile, Worker,
Edge runtime, database SQL, concurrency and browser execution must be verified
in staging before release.

The branch-only review workflow runs disconnected local/mocked tests and attempts a
disposable local Supabase SQL smoke test with no
production credentials or deploy job. Existing public browser checks that need
real catalog records must use staging. A review workflow result does not
validate a staged CAPTCHA or SQL migration.

A fresh migration replay requires a legacy administrator before the pricing
backfill in 20260821190516. The isolated CI job copies
`supabase/tests/local_ci_legacy_admin_fixture.sql` into **its disposable
checkout only**, in migration order before that backfill. It also creates
synthetic local QA businesses after the migrations. These are test-only
fixtures, not deployable migrations; never run them on a hosted project.
No existing migration or hosted account is changed.

## Advance notice and inventory regression

The new notice migration changes all three request paths to measure until
Maldives midnight consistently across session time zones. The dedicated
`maldives_advance_notice_rollback.sql` test checks thresholds immediately
on either side of the real interval in a UTC session. The existing
traveller cancellation rollback checks new, accepted and confirmed stages,
external reservations and double cancellation. The local CI concurrency
fixture commits synthetic records **only in the disposable local container**
and uses two genuinely overlapping SQL sessions; verify the lock wait,
exact inventory and a single release ledger entry. It also verifies a
same-key booking replay creates exactly one enquiry. Do not run
`local_ci_concurrent_cancel_*.sql` on production or shared staging.

The marketplace date dialog initializes without the CDN-dependent transfer
service; transfer data is loaded only when needed. The browser regression
first blocks all remote resources and verifies the date dialog, then uses
a local synthetic Supabase catalogue for the regular marketplace checks.

The local CI also runs a real, rollback-only guest enquiry and trip gateway
test (`local_ci_gateway_guest_trip_rollback.sql`), covering guest ownership,
a lost-result replay, ten selected services, atomic rollback when the second
service fails, retry with the same verified key and rejection of eleven.
Provider CAPTCHA and external Worker/Auth must still be checked on dedicated
staging infrastructure with staging credentials before launch.


## Separate staging provisioning checklist

- Create an isolated Supabase project, never link to the production project. A
  fresh database needs a **real dedicated staging administrator** before the
  historical 20260821190516 backfill. Apply the earlier migrations in sequence,
  provision the admin Auth account through the staging dashboard, and assign
  its admin role through the authorized database bootstrap steps in SETUP.md.
  Do not copy real customer data, production keys or the local-CI admin fixture
  into hosted staging. Disable outbound notification delivery and use only
  dedicated test identities. Complete the remaining migrations in order.
- Choose a separate staging website origin and Turnstile widget allowed hostname.
  Create a distinct Worker and rate-limit binding. Follow the setup above; set
  secrets locally or in the provider dashboard, not chat, source or logs.
  Share only the staging project ref, staging HTTPS website/Worker URLs and
  public site key. A separate static staging build must use only staging public
  config; never publish staging via production main.
- Repository metadata reports Pages enabled. Historical GitHub Actions runs
  show `pages build and deployment` for pushes to main, including commits whose
  checks failed. Treat every main push as a production release; no main push or
  Pages setting change is permitted during review.

## Free disposable CI (no new Supabase project)
The review workflow uses a public repository's standard GitHub-hosted Linux
runner and a temporary Docker Supabase stack. It never calls `supabase link`,
uses no hosted project keys, and does not deploy. Do not run its synthetic SQL
fixtures on a hosted database. The local browser lifecycle starts the Worker
with Wrangler local mode and the Edge Function with the local CLI. The real
Cloudflare public dummy Siteverify pass/fail/duplicate keys are checked
separately. Cloudflare dummy success deliberately returns example.com and lacks
the booking action, so it cannot satisfy our production validation. For the
local full browser flow a throwaway checkout substitutes only the external
provider endpoint, using a one-use fixture response with the correct
hostname/action; the actual Worker, Edge, JWT, rate-limit, SQL and inventory
logic run unchanged. This does not verify live Turnstile scoring, real widgets
or production network/hostname behavior.

## Pre-launch gate (requires owner approval)
- Review both branches and green isolated CI results; no merge or deployment
  until owner explicitly approves. GitHub Pages deployment is automatically
  triggered on main pushes; treat a merge to main as a public deployment.
- Obtain a verified, restorable database backup (schema, roles, data and
  Storage object inventory/backup); keep credentials outside the repository.
  Verify a restore in an isolated local stack. Record the existing deployed
  frontend commit and migration head, service configuration and Worker version.
- Verify free plan limits and available quota. No paid API or hosted project is
  needed for this local review. Real Turnstile credentials must be configured
  privately in the account before launch. Verify actual widget, action,
  hostname, proxy, allowed origins, usage limits and rate-limit binding in an
  approved non-production configuration. Check 429, replay and failure cases.
- Apply reviewed migrations only after explicit production approval. Deploy
 /configure the Edge Function and Worker in the coordinated rollout before
  exposing the new frontend; gateway migration revokes legacy booking RPCs.
  Plan maintenance window or feature gate so existing clients cannot use a
  partially applied setup. Confirm cron job and completed-key retention.
- Smoke test approved test accounts after owner approval: guest/account
  bookings, payment-free request, operator accept/confirm, cancellation,
  inventory, mobile UI and duplicate retry. Never use real customer bookings.
- Rollback: stop the release; restore previous frontend commit and approved
  compatible Worker/Edge version; prefer a forward corrective migration that
  preserves new bookings, idempotency records, and security. Do NOT blindly
  regrant anonymous RPC execution or restore a database over new bookings.
  If a restore is necessary, freeze writes, reconcile post-backup records,
  and use the tested backup under owner approval.

The CI runtime retries with the current pinned Wrangler release. If native
Wrangler remains unavailable, it may continue the browser lifecycle using a
local Node adapter executing the exact Worker request handler and an explicitly
emulated ingress binding. In that case the native Worker test remains FAILED
even if the browser workflow passes; this is not a production binding test.
