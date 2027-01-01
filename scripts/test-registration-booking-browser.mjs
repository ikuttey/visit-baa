import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {readFile} from 'node:fs/promises';
import path from 'node:path';
import {chromium} from 'playwright';
import {browserLaunchOptions} from './browser-launch-options.mjs';
import {maldivesToday,addCalendarDays} from '../assets/js/maldives-date.js';
import {LISTING_CATEGORIES} from '../assets/js/service-catalogs.js';
const root=process.cwd();
const types={'.html':'text/html','.js':'text/javascript','.mjs':'text/javascript','.css':'text/css','.jpg':'image/jpeg','.svg':'image/svg+xml','.png':'image/png'};
const server=createServer(async(req,res)=>{try{const file=path.resolve(root,'.'+decodeURIComponent(new URL(req.url,'http://localhost').pathname));if(!file.startsWith(root+path.sep))throw Error();const body=await readFile(file);res.writeHead(200,{'Content-Type':types[path.extname(file)]||'application/octet-stream'});res.end(body);}catch{res.writeHead(404);res.end();}});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const base='http://127.0.0.1:'+server.address().port;
const day=addCalendarDays(maldivesToday(),10),next=addCalendarDays(day,1);
const mock=(mode,kind='accommodation')=>`
const mode=${JSON.stringify(mode)},kind=${JSON.stringify(kind)},day=${JSON.stringify(day)};
const user=mode==='guest'?null:{id:'user-qa',email:'account@example.invalid',user_metadata:{full_name:'Metadata name',phone:'+960 7770000'}};
const listing={id:'listing-qa',business_id:'business-qa',title:'Review fixture',business_name:'QA business',category:kind==='package'?'excursion':kind,is_package:kind==='package',listing_kind:kind==='package'?'package':kind,island:'Dharavandhoo',summary:'QA only',description:'QA only',price:90,currency:'USD',price_unit:kind==='accommodation'?'per_room_per_night':'per_person',price_per_night:90,is_verified:true,available_spaces:4,maximum_guests:2,number_of_rooms:4,property_type:'Guesthouse',package_transfer_options:kind==='package'?[{direction:'pickup',availability:'included',location:'Dharavandhoo',location_id:'pickup-qa'},{direction:'dropoff',availability:'included',location:'Dharavandhoo',location_id:'dropoff-qa'}]:[],service_pickup_locations:kind==='transfer'?[{location:'Dharavandhoo',location_id:'pickup-qa'}]:[]};
const room={id:'room-qa',listing_id:listing.id,name:'Beachfront double',maximum_guests:2,adult_capacity:2,child_capacity:1,quantity:4,base_price:90,currency:'USD'};
const rows={profiles:user?[{id:user.id,full_name:'Profile name',phone:'+960 7771234'}]:[],user_roles:[{user_id:'user-qa',role:'operator'}],businesses:[],public_listings:[listing],public_accommodation_rooms:kind==='accommodation'?[room]:[],public_room_availability:kind==='accommodation'?[{room_id:room.id,available_date:day,available_quantity:4}]:[],public_room_rate_plans:kind==='accommodation'?[{id:'rate-qa',room_id:room.id,name:'Breakfast',nightly_price:105,currency:'USD'}]:[],public_availability:kind==='transfer'?[{id:'schedule-qa',listing_id:listing.id,available_date:day,start_time:'10:00:00',remaining_spaces:10}]:[]};
function query(table){let filters=[],insert=null,update=null;const b={select(){return b},eq(k,v){filters.push(r=>r[k]===v);return b},neq(k,v){filters.push(r=>r[k]!==v);return b},in(k,v){filters.push(r=>v.includes(r[k]));return b},order(){return b},limit(){return b},gte(){return b},lte(){return b},insert(v){insert=v;return b},update(v){update=v;return b},upsert(){return b},delete(){return b},maybeSingle(){return exec(true)},single(){return exec(true)},then(ok,bad){return exec(false).then(ok,bad)}};
async function exec(single){if(table==='profiles'&&mode==='traveler')await new Promise(r=>setTimeout(r,900));const all=rows[table]||(rows[table]=[]);if(insert){const row={...insert,id:'new-business',owner_id:'user-qa',status:'pending_review',is_active:true,access_role:'owner'};all.push(row);window.__businessPayload=insert;return {data:single?row:[row],error:null};}const result=all.filter(r=>filters.every(f=>f(r)));if(update)result.forEach(r=>Object.assign(r,update));return {data:single?(result[0]||null):result,error:null,count:result.length};}return b;}
const client={auth:{getUser:async()=>({data:{user},error:null}),getSession:async()=>({data:{session:user?{user}:null},error:null}),onAuthStateChange(){return {data:{subscription:{unsubscribe(){}}}}},signOut:async()=>({error:null})},from:query,rpc:async(name)=>({data:name==='operator_accessible_businesses'?rows.businesses:[],error:null}),channel(){return {on(){return this},subscribe(){return this}}},removeChannel(){},storage:{from(){return {createSignedUrl:async()=>({data:{signedUrl:''},error:null}),upload:async(path)=>({data:{path},error:null})}}}};
export const supabase=client,publicSupabase=client,isSupabaseConfigured=true;
export const requireSupabase=()=>client,requirePublicSupabase=()=>client,showConfigurationNotice=()=>false,siteUrl=(p='')=>p;
`;
let browser;
try {
browser=await chromium.launch(browserLaunchOptions());
async function pageFor(viewport,mode,kind){
 const page=await browser.newPage({viewport});
 await page.route('**/*',async route=>{const url=new URL(route.request().url());if(url.origin!==base)return route.abort();if(url.pathname.endsWith('/supabase-client.js'))return route.fulfill({contentType:'text/javascript',body:mock(mode,kind)});if(url.pathname.endsWith('/booking-gateway.js'))return route.fulfill({contentType:'text/javascript',body:'export async function submitProtectedBooking(kind,payload){window.__bookingPayload=payload;return {booking_reference:"QA-UI-123",quoted_total:90,quote_currency:"USD"}}'});return route.continue();});
 return page;
}
async function noOverflow(page,scope){assert.ok(await page.locator(scope).evaluate(el=>el.scrollWidth<=el.clientWidth+2),'Horizontal overflow in '+scope);}
for(const width of [390,1366]){
 const viewport={width,height:900};
 const signup=await pageFor(viewport,'operator');await signup.goto(base+'/register.html');await signup.locator('.registration-approval-steps').waitFor();assert.equal(await signup.locator('.registration-approval-steps li').count(),3);await noOverflow(signup,'body');await signup.close();console.log('PASS signup approval explanation '+width+'px');
 const op=await pageFor(viewport,'operator');await op.goto(base+'/operator-dashboard.html');await op.locator('#businessForm').waitFor({timeout:15000});
 await op.locator('#businessName').fill('QA business');await op.locator('#businessCategory').selectOption('guesthouse_hotel');await op.locator('#businessNext').click();
 await op.locator('#registrationNumberError').waitFor();assert.match(await op.locator('#registrationNumberError').innerText(),/required/i);
 await op.locator('#registrationNumber').fill('QA-REG-001');await op.locator('#businessNext').click();
 assert.equal(await op.locator('#businessPhone').inputValue(),'+960 7771234');await op.locator('#businessPhone').fill('+960 7772222');await op.locator('#businessAddress').fill('QA street');
 await op.locator('#businessMapLink').fill('https://evil.invalid/maps');await op.locator('#businessNext').click();await op.locator('#businessMapLinkError').waitFor();
 await op.locator('#businessMapLink').fill('https://maps.app.goo.gl/Abc123');await op.locator('#businessMapPreview').waitFor();await op.locator('#businessPrevious').click();assert.equal(await op.locator('#businessName').inputValue(),'QA business');await op.locator('#businessNext').click();assert.equal(await op.locator('#businessPhone').inputValue(),'+960 7772222');await op.locator('#businessNext').click();
 await op.locator('#businessDescription').fill('Synthetic business description for local QA.');await op.locator('#businessAccuracyConfirmed').check();await op.locator('#businessTermsAccepted').check();await noOverflow(op,'body');await op.locator('#businessSubmitButton').click();
 await op.waitForFunction(()=>window.__businessPayload);const business=await op.evaluate(()=>window.__businessPayload);assert.equal(business.phone,'+960 7772222');assert.equal(business.registration_number,'QA-REG-001');assert.equal(business.google_maps_url,'https://maps.app.goo.gl/Abc123');await op.close();console.log('PASS business wizard, required number, phone edit, optional map, validation and preserved input '+width+'px');
 const untouched=await pageFor(viewport,'traveler','transfer');await untouched.goto(base+'/listing.html?id=listing-qa&date='+day);await untouched.getByRole('button',{name:'Send booking enquiry'}).click();await untouched.waitForFunction(()=>document.querySelector('#guestPhone').value==='+960 7771234');assert.equal(await untouched.locator('#guestName').inputValue(),'Profile name');assert.equal(await untouched.locator('#guestEmail').inputValue(),'account@example.invalid');await untouched.close();console.log('PASS all three signed-in contact fields prefilled '+width+'px');
 for(const kind of [...LISTING_CATEGORIES,'package']){
  const page=await pageFor(viewport,kind==='accommodation'?'traveler':'guest',kind);
  await page.goto(base+'/listing.html?id=listing-qa&checkin='+day+'&checkout='+next+'&date='+day);
  await page.getByRole('button',{name:'Send booking enquiry'}).click({timeout:15000});
  const visible=id=>page.locator('#'+id).isVisible();
  assert.equal(await visible('checkOutDate'),kind==='accommodation');assert.equal(await visible('roomsRequested'),kind==='accommodation');assert.equal(await visible('roomSelect'),kind==='accommodation');assert.equal(await visible('ratePlanSelect'),kind==='accommodation');assert.equal(await visible('requestedTime'),kind!=='accommodation');assert.equal(await visible('availabilitySelect'),kind==='transfer');assert.equal(await visible('packagePickupSelect'),['transfer','package'].includes(kind));assert.equal(await visible('packageDropoffSelect'),kind==='package');
  if(kind==='transfer'){await page.locator('#availabilitySelect').selectOption('schedule-qa');assert.equal(await page.locator('#requestedDate').isDisabled(),true);assert.equal(await page.locator('#requestedTime').isDisabled(),true);await page.locator('#availabilitySelect').selectOption('');assert.equal(await page.locator('#requestedDate').isEnabled(),true);assert.equal(await page.locator('#requestedTime').isEnabled(),true);await page.locator('#requestedTime').fill('');}
  if(kind==='accommodation'){
    await page.locator('#guestName').fill('Typed name');await page.locator('#guestEmail').fill('typed@example.invalid');await page.locator('#guestEmail').fill('');
    await page.waitForFunction(()=>document.querySelector('#guestPhone').value==='+960 7771234');assert.equal(await page.locator('#guestName').inputValue(),'Typed name');assert.equal(await page.locator('#guestEmail').inputValue(),'');
    await page.locator('#guestEmail').fill('edited@example.invalid');
  }else{assert.equal(await page.locator('#guestEmail').inputValue(),'');await page.locator('#guestName').fill('Guest name');await page.locator('#guestEmail').fill('guest@example.invalid');await page.locator('#guestPhone').fill('+960 7771111');}
  await noOverflow(page,'#enquiryDialog');await page.locator('#enquiryForm button[type=submit]').click();await page.getByRole('heading',{name:'Request sent - not confirmed yet'}).waitFor();assert.equal(await page.locator('#bookingReference').innerText(),'QA-UI-123');assert.equal(await page.locator('#enquiryForm').isVisible(),false);
  const payload=await page.evaluate(()=>window.__bookingPayload);assert.equal(payload.p_check_out_date,kind==='accommodation'?next:null);assert.equal(payload.p_requested_time,null);assert.equal(payload.p_rooms,1);assert.equal(payload.p_guest_email,kind==='accommodation'?'edited@example.invalid':'guest@example.invalid');await page.locator('#bookingAgain').click();assert.equal(await page.locator('#guestEmail').inputValue(),payload.p_guest_email);await page.close();console.log('PASS '+kind+' booking fields, editable contact, status/reference and new request '+width+'px');
 }
}
}finally{await browser?.close();await new Promise(resolve=>server.close(resolve));}
