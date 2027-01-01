import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
const read = p => readFile(new URL('../'+p,import.meta.url),'utf8');
for (const file of ['assets/js/listing-detail.js','assets/js/traveler-dashboard.js']) {
  assert.doesNotMatch(await read(file), /\.rpc\(['"](?:create_(?:priced_|package_)?booking_request|request_trip_bookings)['"]/, 'Booking submission must not bypass the protected gateway');
}
import { processBooking,ipNetwork,isCaptchaVerified } from '../supabase/functions/booking-gateway/core.mjs';
import proxy from '../edge/booking-proxy/worker.mjs';
const migration=await read('supabase/migrations/20270101000400_booking_gateway.sql');
for(const name of ['create_booking_request','create_priced_booking_request','create_package_booking_request','request_trip_bookings','booking_gateway_submit']){
  assert.match(migration,new RegExp('revoke all on function public\\.'+name+'\\('+'[^;]+from public,anon,authenticated'),'Legacy/direct gateway must be restricted');
}
assert.match(migration,/perform 1 from private\.booking_gateway_requests where request_key=p_key for update/);
assert.match(migration,/jsonb_array_length\(v_result\)>10/);
assert.match(migration,/v_count>10/);
assert.match(migration,/grant execute on function public\.booking_gateway_attempt[^;]+to service_role/);
assert.match(migration,/revoke insert on public.booking_enquiries from public,anon,authenticated/);
const actor='c4628391-d603-464e-aa29-0306019ff287',listing='7a42f5c1-618a-475c-83a2-4f89b7c72be8',trip='73d9c283-38fd-4c18-9b7d-903d5e81bca5';
const guest={trustedProxy:true,ip:'192.0.2.1',authorization:null};
const signed={...guest,authorization:'Bearer verified-user-token'};
const single=()=>({kind:'single',idempotencyKey:crypto.randomUUID(),payload:{p_listing_id:listing,p_guest_email:'guest@example.test'}});
const tripSubmission=()=>({kind:'trip',idempotencyKey:crypto.randomUUID(),payload:{p_trip_id:trip}});
function fixture(){
  const records=new Map(),tokens=new Set(),rate=new Map(),calls=[];
  let failNext=false,services=10;
  const deps={
    verifyUser:async token=>{calls.push(['auth',token]);return token==='verified-user-token'?{id:actor}:null;},
    digest:async x=>x,
    verifyCaptcha:async token=>{calls.push(['captcha',token]);if(token==='bad'||tokens.has(token))return false;tokens.add(token);return true;},
    rpc:async (name,args)=>{
      calls.push([name,args]);
      if(name==='booking_gateway_attempt'){
        const i='ip:'+args.p_ip_digest,n=(rate.get(i)||0)+1;rate.set(i,n);
        if(n>5)return {allowed:false,retry_after:600};
        const k='identity:'+args.p_identity_digest,m=(rate.get(k)||0)+1;rate.set(k,m);
        return {allowed:m<=3,retry_after:3600};
      }
      const row=records.get(args.p_key);
      const fingerprint=JSON.stringify([args.p_actor,args.p_kind,args.p_payload]);
      if(row&&row.fingerprint!==fingerprint)return {state:'conflict'};
      if(name==='booking_gateway_lookup')return row?.state||{state:'needs_captcha'};
      if(name==='booking_gateway_authorize'){
        const state={state:'verified'};records.set(args.p_key,{fingerprint,state});return state;
      }
      if(name==='booking_gateway_submit'){
        assert.equal(row.state.state,'verified');
        if(failNext){failNext=false;throw Error('simulated atomic failure');}
        if(args.p_kind==='trip'&&services>10)throw Error('too many services');
        const result=args.p_kind==='trip'?Array.from({length:services},(_,i)=>({id:i})): {booking_reference:'TEST'};
        row.state={state:'completed',result};return row.state;
      }
      throw Error(name);
    }
  };
  return {deps,calls,records,failNext:()=>{failNext=true;},services:n=>{services=n;}};
}
const count=(f,name)=>f.calls.filter(x=>x[0]===name).length;
{
  const f=fixture(),input=single();
  assert.equal((await processBooking(input,guest,f.deps)).status,428);
  assert.equal(count(f,'captcha'),0);
  assert.equal((await processBooking({...input,captchaToken:'valid'},guest,f.deps)).status,200);
  assert.equal(count(f,'auth'),0);
  assert.equal(count(f,'booking_gateway_submit'),1);
  assert.equal(f.calls.find(x=>x[0]==='booking_gateway_submit')[1].p_actor,null);
  assert.equal((await processBooking(input,guest,f.deps)).body.data.booking_reference,'TEST');
  assert.equal(count(f,'captcha'),1);
  assert.equal(count(f,'booking_gateway_submit'),1);
  assert.equal((await processBooking({...input,payload:{...input.payload,p_guest_email:'other@example.test'}},guest,f.deps)).status,409);
}
{
  const f=fixture(),input=tripSubmission();
  assert.equal((await processBooking({...input,captchaToken:'valid'},guest,f.deps)).status,401);
  assert.equal((await processBooking({...input,captchaToken:'valid'},{...signed,authorization:'Bearer forged'},f.deps)).status,401);
  assert.equal((await processBooking({...input,userId:actor},signed,f.deps)).status,400);
  assert.equal((await processBooking({...input,payload:{...input.payload,userId:actor}},signed,f.deps)).status,400);
  const result=await processBooking({...input,captchaToken:'valid'},signed,f.deps);
  assert.equal(result.body.data.length,10);
  assert.equal(count(f,'captcha'),1);
  assert.equal(f.calls.find(x=>x[0]==='booking_gateway_submit')[1].p_actor,actor);
  assert.equal((await processBooking(input,signed,f.deps)).body.data.length,10);
  assert.equal(count(f,'booking_gateway_submit'),1);
}
{
  const f=fixture(),input=tripSubmission();f.failNext();
  await assert.rejects(()=>processBooking({...input,captchaToken:'valid'},signed,f.deps),/atomic failure/);
  assert.equal((await processBooking(input,signed,f.deps)).body.data.length,10);
  assert.equal(count(f,'captcha'),1);assert.equal(count(f,'booking_gateway_authorize'),1);
  assert.equal((await processBooking(input,signed,f.deps)).body.data.length,10);
  assert.equal(count(f,'booking_gateway_submit'),2);
  const other=tripSubmission();f.services(11);
  await assert.rejects(()=>processBooking({...other,captchaToken:'second'},signed,f.deps),/too many services/);
}
{
  const f=fixture();for(let i=0;i<3;i++)assert.equal((await processBooking({...single(),captchaToken:'token'+i},guest,f.deps)).status,200);
  assert.equal((await processBooking({...single(),captchaToken:'blocked'},guest,f.deps)).status,429);
  // The same email remains usable from a different IP, preventing global email lockout.
  assert.equal((await processBooking({...single(),captchaToken:'victim'},{...guest,ip:'198.51.100.2'},f.deps)).status,200);
  const same=single();same.payload.p_guest_email='different@example.test';
  assert.equal((await processBooking({...same,captchaToken:'fifth'},guest,f.deps)).status,200);
  assert.equal((await processBooking({...single(),captchaToken:'sixth'},guest,f.deps)).status,429);
}
{
  const f=fixture();const input=single();
  assert.equal((await processBooking({...input,captchaToken:'bad'},guest,f.deps)).status,422);
  assert.equal(count(f,'booking_gateway_authorize'),0);
  assert.equal((await processBooking({...input,captchaToken:'valid'},{...guest,trustedProxy:false},f.deps)).status,403);
  assert.equal((await processBooking({...input,captchaToken:'valid'},{...guest,ip:'spoofed'},f.deps)).status,403);
  assert.equal((await processBooking({...input,captchaToken:'once'},guest,f.deps)).status,200);
  assert.equal((await processBooking({...single(),captchaToken:'once'},guest,f.deps)).status,422);
}
{
  const f=fixture();
  for(let i=0;i<3;i++)assert.equal((await processBooking({...single(),captchaToken:'a'+i},{...signed,ip:'192.0.2.'+(10+i)},f.deps)).status,200);
  assert.equal((await processBooking({...single(),captchaToken:'a4'},{...signed,ip:'192.0.2.20'},f.deps)).status,429);
}
assert.equal(ipNetwork('2001:db8:1:2::1'),ipNetwork('2001:0db8:0001:0002:ffff:aaaa:bbbb:cccc'));
assert.equal(ipNetwork('192.0.2.12, 192.0.2.13'),null);
{
  const original=globalThis.fetch;
  try{
    const env={BOOKING_INGRESS_LIMIT:{limit:async()=>({success:true})},BOOKING_ALLOWED_ORIGINS:'https://stage.example.test',BOOKING_GATEWAY_URL:'https://backend.example.test/functions/v1/booking-gateway',BOOKING_PROXY_SECRET:'server-only-test-secret-'.repeat(2)};
    globalThis.fetch=async (url,options)=>{
      assert.equal(url,env.BOOKING_GATEWAY_URL);
      assert.equal(options.redirect,'manual');
      assert.equal(options.headers.get('x-booking-proxy-secret'),env.BOOKING_PROXY_SECRET);
      assert.equal(options.headers.get('x-booking-client-ip'),'192.0.2.100');
      assert.equal(options.headers.get('authorization'),'Bearer signed-token');
      return new Response('{"error":"Try again later"}',{status:429,headers:{'Retry-After':'600'}});
    };
    const response=await proxy.fetch(new Request('https://proxy.example.test',{method:'POST',headers:{Origin:'https://stage.example.test','CF-Connecting-IP':'192.0.2.100','X-Booking-Client-IP':'203.0.113.1','X-Booking-Proxy-Secret':'spoof','Authorization':'Bearer signed-token'},body:'{}'}),env);
    assert.equal(response.status,429);assert.equal(response.headers.get('Retry-After'),'600');
    assert.equal((await proxy.fetch(new Request('https://proxy.example.test',{method:'POST',headers:{Origin:'https://unapproved.example.test'},body:'{}'}),env)).status,403);
    const limited=await proxy.fetch(new Request('https://proxy.example.test',{method:'POST',headers:{Origin:'https://stage.example.test','CF-Connecting-IP':'192.0.2.100'},body:'{}'}),{...env,BOOKING_INGRESS_LIMIT:{limit:async()=>({success:false})}});
    assert.equal(limited.status,429);assert.equal(limited.headers.get('Retry-After'),'60');
    let redirects=0;
    globalThis.fetch=async (url,options)=>{redirects++;assert.equal(url,env.BOOKING_GATEWAY_URL);assert.equal(options.redirect,'manual');return new Response(null,{status:302,headers:{Location:'https://untrusted.example.test/collect'}});};
    const rejected=await proxy.fetch(new Request('https://proxy.example.test',{method:'POST',headers:{Origin:'https://stage.example.test','CF-Connecting-IP':'192.0.2.100',Authorization:'Bearer signed-token'},body:'{}'}),env);
    assert.equal(rejected.status,503);assert.equal(rejected.headers.get('Location'),null);assert.equal(redirects,1);
  }finally{globalThis.fetch=original;}
}
const hosts=new Set(['stage.example.test']);
assert.equal(isCaptchaVerified({success:true,action:'booking',hostname:'stage.example.test'},hosts),true);
assert.equal(isCaptchaVerified({success:false,action:'booking',hostname:'stage.example.test'},hosts),false);
assert.equal(isCaptchaVerified({success:true,action:'login',hostname:'stage.example.test'},hosts),false);
assert.equal(isCaptchaVerified({success:true,action:'booking',hostname:'evil.example.test'},hosts),false);
console.log('Booking gateway regression checks passed (mocked Edge dependencies, proxy, source ACL/transaction guards; not live SQL or Turnstile).');
