#!/usr/bin/env bash
# CI only. All data goes to disposable local containers. No hosted credentials,
# Cloudflare login, purchased APIs, deploy, or remote database link.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true # disposable CI checkout only
test ! -e edge/booking-proxy/.dev.vars
eval "$(supabase status -o env)"
test "$API_URL" = "http://127.0.0.1:54321"
export API_URL SERVICE_ROLE_KEY QA_PASSWORD="$(openssl rand -hex 24)"
export BOOKING_PROXY_SECRET="$(openssl rand -hex 32)"
export BOOKING_RATE_LIMIT_SECRET="$(openssl rand -hex 32)"
# Mask ephemeral credentials (even though they cannot access a hosted project).
printf '::add-mask::%s\n' "$QA_PASSWORD" "$BOOKING_PROXY_SECRET" "$BOOKING_RATE_LIMIT_SECRET"
node scripts/local-ci-create-browser-users.mjs
docker exec -i supabase_db_visit-baa psql -U postgres -d postgres -v ON_ERROR_STOP=1 < supabase/tests/local_ci_browser_booking_fixture.sql
# Use a fixture provider on the Docker host only; do not alter verification logic.
# The real dummy Siteverify request is executed in a separate CI step.
temp="$(mktemp -d)"
cp supabase/functions/booking-gateway/index.ts "$temp/index.ts"
cp edge/booking-proxy/wrangler.toml "$temp/wrangler.toml"
cleanup(){
  kill "${worker_pid:-}" "${edge_pid:-}" "${captcha_pid:-}" "${adapter_pid:-}" 2>/dev/null || true
  cp "$temp/index.ts" supabase/functions/booking-gateway/index.ts
  cp "$temp/wrangler.toml" edge/booking-proxy/wrangler.toml
  rm -f edge/booking-proxy/worker-local.mjs edge/booking-proxy/.dev.vars
  rm -rf "$temp"
}
trap cleanup EXIT
node scripts/local-ci-captcha-fixture.mjs >"$temp/captcha.log" 2>&1 & captcha_pid=$!
# Linux Docker host address: use the local DB container's bridge gateway.
host_gateway="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.Gateway}}{{end}}' supabase_db_visit-baa)"
test -n "$host_gateway"
python - "$host_gateway" <<'PY'
import sys
from pathlib import Path
p=Path('supabase/functions/booking-gateway/index.ts')
s=p.read_text()
old='https://challenges.cloudflare.com/turnstile/v0/siteverify'
assert s.count(old)==1
p.write_text(s.replace(old,'http://'+sys.argv[1]+':8791/siteverify'))
PY
# Real function source and production checks, with a disposable fixture URL.
cat >"$temp/edge.env" <<ENV
BOOKING_PROXY_SECRET=$BOOKING_PROXY_SECRET
BOOKING_RATE_LIMIT_SECRET=$BOOKING_RATE_LIMIT_SECRET
TURNSTILE_SECRET_KEY=local-provider-fixture-not-a-real-secret
TURNSTILE_ALLOWED_HOSTNAMES=127.0.0.1
ENV
supabase functions serve booking-gateway --env-file "$temp/edge.env" >"$temp/edge.log" 2>&1 & edge_pid=$!
# Wrangler does not have a globally trusted CF-Connecting-IP in local mode;
# emulate that platform-provided header at the local, loopback-only ingress.
cat >edge/booking-proxy/worker-local.mjs <<'JS'
import worker from './worker.mjs';
export default { async fetch(request,env){
 if(new URL(request.url).pathname==='/__qa-health'){
  const result={configured:!!(env.BOOKING_GATEWAY_URL&&env.BOOKING_PROXY_SECRET&&env.BOOKING_ALLOWED_ORIGINS),binding:typeof env.BOOKING_INGRESS_LIMIT?.limit==='function'};
  try{result.limit=await env.BOOKING_INGRESS_LIMIT.limit({key:'qa-health'});}catch(error){result.limitError=error.name+': '+error.message;}
  try{const response=await fetch(env.BOOKING_GATEWAY_URL,{method:'POST',headers:{'Content-Type':'application/json','X-Booking-Proxy-Secret':env.BOOKING_PROXY_SECRET,'X-Booking-Client-IP':'127.0.0.1'},body:'{}'});result.upstream=response.status;}catch(error){result.upstreamError=error.name+': '+error.message;}
  return Response.json(result);
 }
 const headers=new Headers(request.headers);headers.set('CF-Connecting-IP','127.0.0.1');return worker.fetch(new Request(request,{headers}),env);
} };
JS
sed -i 's/main = "worker.mjs"/main = "worker-local.mjs"/' edge/booking-proxy/wrangler.toml
cat >edge/booking-proxy/.dev.vars <<ENV
BOOKING_GATEWAY_URL=$API_URL/functions/v1/booking-gateway
BOOKING_ALLOWED_ORIGINS=http://127.0.0.1:8790
BOOKING_PROXY_SECRET=$BOOKING_PROXY_SECRET
ENV
WRANGLER_SEND_METRICS=false npx --yes wrangler@4.177.0 dev --local --ip 127.0.0.1 --port 8787 --config edge/booking-proxy/wrangler.toml --persist-to "$temp/wrangler-state" >"$temp/worker.log" 2>&1 & worker_pid=$!
# A direct request must be rejected by the actual Edge Function; a proxy
# request with an invalid payload must be rejected by the actual gateway.
ready=0
for i in {1..60}; do
  direct="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$API_URL/functions/v1/booking-gateway" -d '{}' || true)"
  proxy=000
  if [[ "$direct" == 403 ]]; then proxy="$(curl -s -o "$temp/proxy-response.json" -w '%{http_code}' -X POST http://127.0.0.1:8787 -H 'Origin: http://127.0.0.1:8790' -H 'Content-Type: application/json' -d '{}' || true)"; fi
  if [[ "$direct" == 403 && "$proxy" == 400 ]];then ready=1;break;fi
  sleep 2
done
native_ready="$ready"
proxy_url=http://127.0.0.1:8787
if [[ "$ready" != 1 ]];then
  echo "Local Edge/Worker not ready (direct=$direct proxy=$proxy)"
  if [[ -f "$temp/proxy-response.json" ]];then cat "$temp/proxy-response.json";echo;fi
  curl -fsS --max-time 10 http://127.0.0.1:8787/__qa-health || true;echo
  tail -30 "$temp/worker.log"
  echo "Native Wrangler runtime BLOCKED; continuing browser lifecycle with actual Worker handler running locally in a Node adapter (emulated binding)."
  proxy_url=http://127.0.0.1:8788
  node scripts/local-ci-worker-node.mjs >"$temp/adapter.log" 2>&1 & adapter_pid=$!
  for i in {1..20};do
    proxy="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$proxy_url" -H 'Origin: http://127.0.0.1:8790' -H 'Content-Type: application/json' -d '{}' || true)"
    [[ "$proxy" == 400 ]] && break
    sleep 1
  done
  test "$direct" = 403
  test "$proxy" = 400
else
  echo "Local Edge direct rejection and native Wrangler invalid submission rejection PASS"
fi
SUPABASE_URL="$API_URL" SUPABASE_ANON_KEY="$ANON_KEY" BOOKING_GATEWAY_URL="$proxy_url" TURNSTILE_SITE_KEY="local-fixture" npm run config
node scripts/test-local-booking-lifecycle-browser.mjs

# Supplementary ingress rate limit: local-only invalid requests, no bookings.
BOOKING_TEST_PROXY_URL="$proxy_url" node --input-type=module <<'JS'
import assert from 'node:assert/strict';
let limited=false;
for(let i=0;i<70;i++){
 const response=await fetch(process.env.BOOKING_TEST_PROXY_URL,{method:'POST',headers:{Origin:'http://127.0.0.1:8790','Content-Type':'application/json'},body:'{}'});
 if(response.status===429){assert.equal(response.headers.get('retry-after'),'60');limited=true;break;}
 assert.equal(response.status,400);
}
assert.ok(limited,'Local rate-limit binding did not enforce threshold');
console.log('PASS: local rate limit responded 429 with Retry-After 60.');
JS

if [[ "$native_ready" != 1 ]];then
  echo "Native Wrangler runtime still unverified; browser workflow above ran with the explicit Node adapter."
  exit 1
fi
