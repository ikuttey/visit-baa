import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { chromium } from 'playwright';
import { browserLaunchOptions } from './browser-launch-options.mjs';

const server=createServer(async(req,res)=>{
  if(req.url==='/'){
    res.writeHead(200,{'Content-Type':'text/html'});
    res.end('<!doctype html><title>Isolated booking UI test</title><script>window.BAA_CONFIG={bookingGatewayUrl:location.origin+"/booking-test",turnstileSiteKey:"mock-site-key"};window.captchaRenders=0;window.session=null;</script>');
  }else if(req.url==='/assets/js/booking-gateway.js'){
    res.writeHead(200,{'Content-Type':'application/javascript'});res.end(await readFile(new URL('../assets/js/booking-gateway.js',import.meta.url)));
  }else if(req.url==='/assets/js/supabase-client.js'){
    res.writeHead(200,{'Content-Type':'application/javascript'});res.end('export const requireSupabase=()=>({auth:{getSession:async()=>({data:{session:window.session},error:null})}});');
  }else{res.writeHead(404);res.end();}
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
let browser;
try{
  browser=await chromium.launch(browserLaunchOptions());
  const base='http://127.0.0.1:'+server.address().port;
  const page=await browser.newPage({viewport:{width:375,height:812}});
  const records=new Map();let mode='success',lost=false,verified=0,created=0;
  const requests=[];
  await page.route('https://challenges.cloudflare.com/**',route=>route.fulfill({contentType:'application/javascript',body:
    'window.turnstile={render(node,options){window.captchaRenders++;if(options.action!=="booking")throw Error("wrong action");const b=document.createElement("button");b.textContent="Complete test challenge";b.onclick=()=>options.callback("test-token-"+window.captchaRenders);node.append(b);return node;},remove(node){node.replaceChildren();}};'}));
  await page.route(base+'/booking-test',async route=>{
    const request=route.request(),input=request.postDataJSON();requests.push({input,authorization:request.headers().authorization});
    const reply=(status,body)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)});
    if(mode==='limited')return reply(429,{code:'rate_limited',error:'Too many booking requests'});
    const existing=records.get(input.idempotencyKey);
    if(existing)return reply(200,{data:existing});
    if(!input.captchaToken)return reply(428,{code:'captcha_required',error:'Complete security check'});
    verified++;created++;
    const result=input.kind==='trip'?Array.from({length:10},(_,i)=>({id:String(i)})):{booking_reference:'TEST-'+created,quoted_total:90,quote_currency:'USD'};
    records.set(input.idempotencyKey,result);
    if(mode==='lost'&&!lost){lost=true;return route.abort('failed');}
    return reply(200,{data:result});
  });
  await page.goto(base);
  const begin=(kind,payload)=>page.evaluate(async({kind,payload})=>{
    const {submitProtectedBooking}=await import('/assets/js/booking-gateway.js');
    window.bookingTask=submitProtectedBooking(kind,payload).then(data=>({data}),error=>({error:error.message}));
  },{kind,payload});
  const finish=()=>page.evaluate(()=>window.bookingTask);
  const challenge=async()=>{await page.getByRole('dialog').waitFor();await page.getByRole('button',{name:'Complete test challenge'}).click();};
  const listing={p_listing_id:'7a42f5c1-618a-475c-83a2-4f89b7c72be8',p_guest_email:'guest@example.test'};
  mode='lost';await begin('single',listing);await challenge();
  assert.match((await finish()).error,/retry with the same details/i);
  assert.equal(created,1);assert.equal(await page.evaluate(()=>window.captchaRenders),1);
  await begin('single',listing);assert.equal((await finish()).data.booking_reference,'TEST-1');
  assert.equal(created,1);assert.equal(verified,1);
  assert.equal(requests[0].input.idempotencyKey,requests[2].input.idempotencyKey);
  assert.ok(requests.every(r=>!r.authorization));
  await page.evaluate(()=>window.session={access_token:'verified-test-session',user:{id:'test-actor'}});
  mode='success';await begin('trip',{p_trip_id:'73d9c283-38fd-4c18-9b7d-903d5e81bca5'});await challenge();
  assert.equal((await finish()).data.length,10);
  assert.equal(await page.evaluate(()=>window.captchaRenders),2);assert.equal(verified,2);
  assert.equal(requests.at(-1).authorization,'Bearer verified-test-session');
  assert.deepEqual(Object.keys(requests.at(-1).input.payload),['p_trip_id']);
  mode='limited';await begin('single',{...listing,p_guest_email:'other@example.test'});
  assert.match((await finish()).error,/try again later/i);assert.equal(await page.evaluate(()=>window.captchaRenders),2);
  mode='success';await begin('single',{...listing,p_guest_email:'cancel@example.test'});
  await page.getByRole('dialog').waitFor();await page.getByRole('button',{name:'Cancel',exact:true}).click();
  assert.match((await finish()).error,/cancelled/i);assert.equal(await page.getByRole('dialog').count(),0);assert.equal(created,2);
  console.log('Isolated booking browser tests passed: guest/signed trip, one CAPTCHA, lost-response retry, quota and cancellation.');
}finally{await browser?.close();await new Promise(resolve=>server.close(resolve));}
