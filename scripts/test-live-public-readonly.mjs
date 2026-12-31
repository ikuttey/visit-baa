import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {browserLaunchOptions} from './browser-launch-options.mjs';
// Optional safe diagnostic for a deployed site. Never sends a reservation,
// payment, email, or other write. Check expected catalogue counts separately
// if running against changing production data.
if(!process.env.VISIT_BAA_QA_URL)throw new Error('Set VISIT_BAA_QA_URL to an authorized deployment');
const base=new URL(process.env.VISIT_BAA_QA_URL);
const expected=JSON.parse(process.env.VISIT_BAA_QA_EXPECTED_COUNTS||'{}');
const browser=await chromium.launch(browserLaunchOptions('chrome'));
try{
 const cases=[['index.html',390],['listings.html?category=excursion',390],['listings.html?category=conservation_experience',390],['listings.html?category=accommodation',1366],['listings.html?category=transfer',1366],['register.html',390],['login.html',390],['traveler-register.html',390],['forgot-password.html',390],['reset-password.html',390]];
 async function check([url,width]){
  const page=await browser.newPage({viewport:{width,height:width<700?844:900}});
  const attemptedWrites=[],errors=[],requestFailures=[];
  await page.route('**/*',route=>{
   const request=route.request(),method=request.method(),url=new URL(request.url());
   // Supabase creates read-only signed media URLs using POST. Permit only
   // public-catalogue media buckets, never payment proofs or arbitrary RPCs.
   const publicMediaSign=method==='POST'&&url.hostname.endsWith('.supabase.co')&&/^\/storage\/v1\/object\/sign\/(?:business-logos|business-gallery|listing-covers|listing-gallery|room-gallery)\//.test(url.pathname);
   if(['GET','HEAD','OPTIONS'].includes(method)||publicMediaSign)return route.continue();
   attemptedWrites.push(method+' '+url.hostname+url.pathname);return route.abort();
  });
  page.on('pageerror',e=>errors.push(e.message));page.on('requestfailed',r=>requestFailures.push(r.resourceType()+': '+new URL(r.url()).hostname+' '+r.failure()?.errorText));
  const target=new URL(url,base),category=target.searchParams.get('category');
  const response=await page.goto(target.href,{waitUntil:'networkidle',timeout:60000});
  if(category){
   await page.locator('#listingsMessage').waitFor({state:'hidden',timeout:20000});
   assert.equal(await page.locator('#categoryFilter').inputValue(),category);
   if(Object.hasOwn(expected,category))assert.equal(await page.locator('#listingGrid .listing-card').count(),Math.min(expected[category],12));
  }
  const dimensions=await page.evaluate(()=>({width:innerWidth,scrollWidth:document.documentElement.scrollWidth,cardCount:document.querySelectorAll('#listingGrid .listing-card').length,brokenImages:[...document.images].filter(img=>img.complete&&img.naturalWidth===0).length,loadMs:Math.round(performance.getEntriesByType('navigation')[0].loadEventEnd),transferBytes:performance.getEntriesByType('resource').reduce((s,r)=>s+r.transferSize,0)}));
  assert.equal(response.status(),200);assert.ok(dimensions.scrollWidth<=width+1,url+' overflows');
  assert.deepEqual(errors,[],url+' page errors');assert.deepEqual(attemptedWrites,[],url+' attempted a write');
  console.log(JSON.stringify({url,http:response.status(),...dimensions,errors,requestFailures}));
  await page.close();
 }
 for(let i=0;i<cases.length;i+=3)await Promise.all(cases.slice(i,i+3).map(check));
 console.log('Live read-only public smoke passed.');
}finally{await browser.close();}
