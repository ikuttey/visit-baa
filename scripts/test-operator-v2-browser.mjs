import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import { browserLaunchOptions } from './browser-launch-options.mjs';

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const types={'.html':'text/html','.js':'text/javascript','.css':'text/css','.png':'image/png','.svg':'image/svg+xml'};
const server=createServer(async(request,response)=>{try{const pathname=decodeURIComponent(new URL(request.url,'http://localhost').pathname);if(pathname==='/favicon.ico'){response.writeHead(204);response.end();return;}const file=path.resolve(root,`.${pathname}`);if(!file.startsWith(root))throw new Error('Not found');response.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});response.end(await readFile(file));}catch{response.writeHead(404);response.end('Not found');}});
await new Promise((resolve)=>server.listen(0,'127.0.0.1',resolve));

function mockModule(role='owner',twoBusinesses=false,fixture=''){return `
const user={id:'00000000-0000-4000-8000-000000000001',email:'operator@example.com',user_metadata:{full_name:'Test Operator'}};
const verified={id:'00000000-0000-4000-8000-000000000010',owner_id:user.id,business_name:'Verified Test Guesthouse',island:'Dharavandhoo',status:'verified',is_active:true,access_role:'${role}',category:'guesthouse_hotel'};
const pending={...verified,id:'00000000-0000-4000-8000-000000000011',business_name:'Pending Test Business',status:'pending_review',is_active:false};
const businesses=${twoBusinesses?'[pending,verified]':'[verified]'};
const fixture=${JSON.stringify(fixture)};
window.__operatorTestCalls=[];
// Independent fixture date reference: the business day is in Maldives, not
// the GitHub runner's timezone. Preserve room-price and stock assertions.
const parts=Object.fromEntries(new Intl.DateTimeFormat('en-CA',{timeZone:'Indian/Maldives',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date()).map(({type,value})=>[type,value]));const day=parts.year+'-'+parts.month+'-'+parts.day;const weekday=new Date(day+'T12:00:00Z').getUTCDay();
if(fixture==='transport')verified.category='speedboat_transfer';if(fixture==='experiences')verified.category='snorkelling_excursion';
const rows={
 user_roles:[{user_id:user.id,role:'operator'}],businesses,
 listings:[],accommodation_rooms:[],room_rate_plans:[],room_availability:[],room_rate_calendar:[],availability:[],listing_schedule_rules:[],listing_schedule_exceptions:[],
 booking_enquiries:[],external_transport_bookings:[],payment_references:[],enquiry_messages:[],reviews:[],review_responses:[],promotions:[],operator_notification_preferences:[],operator_audit_log:[],listing_arrival_guides:[],
 business_images:[],listing_images:[],room_images:[],listing_policies:[],transfer_route_details:[],listing_package_details:[],listing_price_components:[],
 public_transport_locations:[],public_activity_types:[
  {slug:'snorkelling',name:'Snorkelling',description:'Snorkelling activity',listing_categories:['excursion','snorkelling'],sort_order:1},
  {slug:'dolphin_cruise',name:'Dolphin cruise',description:'Cruise activity',listing_categories:['excursion'],sort_order:2},
  {slug:'sandbank',name:'Sandbank visit',description:'Sandbank activity',listing_categories:['excursion'],sort_order:3}
 ]
};
if(fixture==='rooms'){
 rows.listings=[{id:'hotel',business_id:verified.id,title:'Test hotel',category:'accommodation',status:'published',currency:'USD'}];
 rows.accommodation_rooms=[{id:'room-a',listing_id:'hotel',name:'Garden',quantity:2,base_price:90,currency:'USD',is_active:true},{id:'room-b',listing_id:'hotel',name:'Garden Suite',quantity:5,base_price:120,currency:'USD',is_active:true}];
 rows.room_rate_plans=[{id:'rate-b',room_id:'room-b',name:'Breakfast',pricing_mode:'fixed',nightly_price:140,is_active:true}];
 rows.room_availability=[{room_id:'room-b',available_date:day,sellable_quantity:3,available_quantity:2,held_quantity:1,booked_quantity:0,external_booked_quantity:0,price_override:125,minimum_stay:2,stop_sell:false,is_blocked:false}];
 rows.room_rate_calendar=[{room_id:'room-b',rate_plan_id:'rate-b',available_date:day,price_override:155,minimum_stay:3,stop_sell:true}];
}
if(fixture==='experiences'){
 rows.listings=[{id:'experience-a',business_id:verified.id,title:'Test excursion',category:'excursion',status:'published',currency:'USD'},{id:'experience-b',business_id:verified.id,title:'Test conservation',category:'conservation_experience',status:'published',currency:'USD'},{id:'revision',business_id:verified.id,title:'Pending revision',category:'excursion',status:'draft',revision_of_listing_id:'experience-a',currency:'USD'}];
}
if(fixture==='transport'){
 rows.listings=[{id:'route-a',business_id:verified.id,title:'Test transfer',category:'transfer',status:'published',currency:'USD'}];
 rows.listing_schedule_rules=[{id:'rule-a',listing_id:'route-a',start_time:'09:00:00',end_time:'10:00:00',day_of_week:weekday,capacity:15,valid_from:day,is_active:true}];
 rows.availability=[{id:'departure-a',listing_id:'route-a',schedule_rule_id:'rule-a',available_date:day,start_time:'09:00:00',end_time:'10:00:00',sellable_capacity:15,max_capacity:15,remaining_spaces:12,held_spaces:1,booked_spaces:2,external_booked_spaces:0,stop_sell:false,is_blocked:false}];
 rows.booking_enquiries=[{id:'booking-a',business_id:verified.id,availability_id:'departure-a',booking_reference:'VB-TEST',guest_full_name:'Test Visit Baa Guest',guest_count:2,status:'confirmed'}];
 rows.listing_schedule_exceptions=[{listing_id:'route-a',available_date:day,start_time:'09:00:00',note:'Existing note',override_capacity:15,is_cancelled:false}];
}
function query(table){const state={filters:[],op:'select',payload:null,count:false};const builder={
 select(_cols,opts){state.count=opts?.count==='exact';return builder},order(){return builder},limit(){return builder},range(){return builder},gte(c,v){state.filters.push(['gte',c,v]);return builder},lte(c,v){state.filters.push(['lte',c,v]);return builder},eq(c,v){state.filters.push(['eq',c,v]);return builder},in(c,v){state.filters.push(['in',c,v]);return builder},
 insert(payload){state.op='insert';state.payload=payload;return builder},update(payload){state.op='update';state.payload=payload;return builder},upsert(payload){state.op='upsert';state.payload=payload;return builder},delete(){state.op='delete';return builder},maybeSingle(){return execute(true)},single(){return execute(true)},then(resolve,reject){return execute(false).then(resolve,reject)}
};
 function matches(row){return state.filters.every(([kind,c,v])=>kind==='eq'?row[c]===v:kind==='in'?v.includes(row[c]):kind==='gte'?row[c]>=v:row[c]<=v)}
 async function execute(single){const tableRows=rows[table]||(rows[table]=[]);if(state.op==='insert'){const incoming=Array.isArray(state.payload)?state.payload:[state.payload];for(const item of incoming)tableRows.push({id:item.id||crypto.randomUUID(),created_at:new Date().toISOString(),...item});}if(state.op==='update')tableRows.filter(matches).forEach((row)=>Object.assign(row,state.payload));if(state.op==='upsert'){const incoming=Array.isArray(state.payload)?state.payload:[state.payload];for(const item of incoming){const current=tableRows.find((row)=>row.id===item.id||row.listing_id===item.listing_id);current?Object.assign(current,item):tableRows.push({id:item.id||crypto.randomUUID(),...item});}}if(state.op==='delete')for(let i=tableRows.length-1;i>=0;i--)if(matches(tableRows[i]))tableRows.splice(i,1);const data=tableRows.filter(matches).map((row)=>({...row}));return {data:single?(data[0]||null):data,error:null,count:state.count?data.length:null};}
 return builder;
}
const client={
 auth:{getUser:async()=>({data:{user},error:null}),signOut:async()=>({error:null})},from:query,
 rpc:async(name,payload)=>{window.__operatorTestCalls.push({name,payload});
 if(name==='operator_create_external_transport_booking'){const a=rows.availability[0];if(payload.p_seats>a.remaining_spaces)return {error:{message:'Not enough remaining seats'}};rows.external_transport_bookings.push({id:payload.p_request_id,business_id:verified.id,availability_id:payload.p_departure_id,source:payload.p_source,guest_name:payload.p_guest_name,reference:payload.p_reference,seats:payload.p_seats,status:'active'});a.external_booked_spaces+=payload.p_seats;a.remaining_spaces-=payload.p_seats;return {data:payload.p_request_id,error:null};}
 if(name==='operator_cancel_external_transport_booking'){const a=rows.availability[0],b=rows.external_transport_bookings.find(r=>r.id===payload.p_booking_id);if(b?.status==='active'){b.status='cancelled';a.external_booked_spaces-=b.seats;a.remaining_spaces+=b.seats;}return {data:true,error:null};}
 if(name==='operator_set_room_calendar_range')return {data:1,error:null};
 if(name==='operator_upsert_schedule_exception'){const a=rows.availability[0];a.sellable_capacity=payload.p_override_capacity;a.remaining_spaces=a.sellable_capacity-a.held_spaces-a.booked_spaces-(a.external_booked_spaces||0);a.stop_sell=payload.p_is_cancelled;return {data:{},error:null};}
 if(name==='operator_delete_schedule_exception')return {data:true,error:null};
 if(name==='operator_set_schedule_rule_state'){rows.listing_schedule_rules[0].is_active=payload.p_active;return {data:{},error:null};}
 if(name==='operator_generate_listing_schedule')return {data:1,error:null};if(name==='operator_accessible_businesses')return {data:businesses,error:null};if(name==='operator_finance_payment_queue')return {data:[],error:null};if(name.includes('analytics'))return {data:{confirmed_bookings:0,confirmed_value_by_currency:{},adr_by_currency:{},listing_views:0},error:null};if(name==='owner_list_business_staff')return {data:[],error:null};return {data:null,error:null};},
 storage:{from(){return{upload:async(_path)=>({data:{path:_path},error:null}),createSignedUrl:async(path)=>({data:{signedUrl:'data:image/png;base64,iVBORw0KGgo='},error:null}),remove:async()=>({data:[],error:null})}}},
 channel(){const channel={on(){return channel},subscribe(){return channel}};return channel},removeChannel(){return Promise.resolve()}
};
export const supabase=client;export const publicSupabase=client;export const isSupabaseConfigured=true;export function requireSupabase(){return client}export function requirePublicSupabase(){return client}export function showConfigurationNotice(){return false}export function siteUrl(v=''){return v}
`;}

const browser=await chromium.launch(browserLaunchOptions());
const base=`http://127.0.0.1:${server.address().port}`;
async function openWorkspace(pageName,role){const page=await browser.newPage({viewport:{width:1280,height:900}});const errors=[];page.on('pageerror',(e)=>errors.push(e.message));await page.route(/\/assets\/js\/supabase-client\.js$/,route=>route.fulfill({contentType:'text/javascript',body:mockModule(role,false)}));await page.route('https://cdn.jsdelivr.net/**',route=>route.fulfill({contentType:'text/javascript',body:'window.supabase=window.supabase||{};'}));const response=await page.goto(`${base}/${pageName}`,{waitUntil:'networkidle'});assert.equal(response.status(),200,`${pageName} should load`);assert.equal(await page.locator('.operator-v2-shell').count(),1,`${pageName} must render the V2 shell`);assert.deepEqual(errors,[],`${pageName} page errors:\n${errors.join('\n')}`);await page.close();}

try{
  const ownerPages=['operator-overview.html','operator-dashboard.html','operator-content.html','operator-calendar.html','operator-reservations.html','operator-rates.html','operator-inbox.html','operator-reviews.html','operator-analytics.html','operator-settings.html','operator-availability.html','operator-payments.html','operator-more.html'];
  for(const page of ownerPages)await openWorkspace(page,'owner');
  for(const page of ['operator-overview.html','operator-content.html','operator-calendar.html','operator-reservations.html','operator-inbox.html','operator-payments.html'])await openWorkspace(page,'manager');
  for(const page of ['operator-overview.html','operator-calendar.html','operator-reservations.html','operator-inbox.html','operator-availability.html','operator-analytics.html'])await openWorkspace(page,'reservations');
  for(const page of ['operator-overview.html','operator-content.html','operator-rates.html','operator-settings.html'])await openWorkspace(page,'content');
  for(const page of ['operator-overview.html','operator-payments.html','operator-analytics.html','operator-settings.html'])await openWorkspace(page,'finance');

  const page=await browser.newPage({viewport:{width:390,height:844}});const errors=[];page.on('pageerror',(e)=>errors.push(e.message));await page.route(/\/assets\/js\/supabase-client\.js$/,route=>route.fulfill({contentType:'text/javascript',body:mockModule('owner',true)}));await page.route('https://cdn.jsdelivr.net/**',route=>route.fulfill({contentType:'text/javascript',body:'window.supabase=window.supabase||{};'}));await page.addInitScript(()=>localStorage.setItem('baa_operator_business_id','00000000-0000-4000-8000-000000000011'));await page.goto(`${base}/operator-content.html`,{waitUntil:'networkidle'});assert.equal(await page.locator('#newListing').isDisabled(),true,'pending business must keep New listing disabled');await page.locator('#businessSwitcher').selectOption('00000000-0000-4000-8000-000000000010');await page.waitForFunction(()=>!document.querySelector('#newListing').disabled);assert.equal(await page.locator('#advancedListingActivityPanel').count(),1,'advanced listing UI must stay loaded after business switch');await page.locator('#newListing').click();assert.equal(await page.locator('#listingPriceUnit').inputValue(),'per_room_per_night','new accommodation must use a valid nightly price unit');const categories=await page.locator('#listingCategory option').evaluateAll(options=>options.map(option=>option.value).filter(Boolean));assert.deepEqual(categories.sort(),['accommodation','community_experience','conservation_experience','diving','excursion','fishing','food_dining','other','snorkelling','transfer','watersports'],'all database listing categories must be offered');await page.locator('#listingCategory').selectOption('excursion');await page.locator('#listingKind').selectOption('excursion_package');await page.locator('#editorTabs [data-section=service]').click();assert.equal(await page.locator('#packageFields').isVisible(),true,'excursion package fields must be reachable');assert.ok(await page.locator('[name=listingActivity]').count()>=2,'structured activities must be available');await page.locator('#editorTabs [data-section=core]').click();await page.locator('#listingCategory').selectOption('conservation_experience');assert.equal(await page.locator('#listingKind').inputValue(),'standard');await page.locator('#listingCategory').selectOption('accommodation');await page.locator('#listingCategory').selectOption('transfer');assert.equal(await page.locator('#listingPriceUnit').inputValue(),'per_person','transfer defaults to a valid per-person price');assert.equal(await page.locator('#priceComponentPanel').count(),1,'separate-charge editor must be available');const dims=await page.evaluate(()=>({viewport:innerWidth,document:document.documentElement.scrollWidth}));assert.ok(dims.document<=dims.viewport+2,`mobile Listings overflows (${dims.document}/${dims.viewport})`);assert.deepEqual(errors,[],errors.join('\n'));await page.close();

  {
    const p=await browser.newPage({viewport:{width:390,height:844}});const errors=[];p.on('pageerror',e=>errors.push(e.message));
    await p.route(/\/assets\/js\/supabase-client\.js$/,route=>route.fulfill({contentType:'text/javascript',body:mockModule('owner',false)}));
    await p.route('https://cdn.jsdelivr.net/**',route=>route.fulfill({contentType:'text/javascript',body:'window.supabase=window.supabase||{};'}));
    await p.goto(base+'/operator-content.html',{waitUntil:'networkidle'});
    await p.locator('#newListing').click();
    await p.locator('#listingTitle').fill('Synthetic room pricing QA');
    await p.locator('#listingSummary').fill('Test different room views and prices');
    await p.locator('#listingDescription').fill('Internal test only');
    await p.locator('#listingPrice').fill('65');
    await p.locator('#editorTabs [data-section=rooms]').click();
    for(const [name,view,price] of [['Garden Double','Garden view','65'],['Beachfront Double','Beachfront','125']]){
      await p.locator('#addRoom').click();await p.locator('#roomEditor').waitFor({state:'visible'});
      await p.locator('#roomName').fill(name);await p.locator('#roomView').fill(view);await p.locator('#roomBasePrice').fill(price);
      await p.locator('#saveRoom').click();await p.locator('#roomEditor').waitFor({state:'hidden'});
      await p.waitForFunction(()=>!document.querySelector('#saveRoom').disabled);
    }
    assert.match(await p.locator('#roomsTable').innerText(),/Garden view/);assert.match(await p.locator('#roomsTable').innerText(),/Beachfront/);
    assert.equal(await p.locator('#roomsTable tbody tr').count(),2);
    await p.locator('#editorTabs [data-section=core]').click();assert.equal(await p.locator('#listingPrice').inputValue(),'65');
    assert.equal(await p.locator('#listingPrice').evaluate(el=>el.readOnly),true);
    await p.locator('#editorTabs [data-section=rooms]').click();assert.equal(await p.locator('#roomsTable a[href*="operator-rates.html?listing="]').count(),2);
    assert.deepEqual(errors,[]);await p.close();console.log('Separate room views, automatic draft, base rates and rate links passed.');
  }
  for(const pageName of ownerPages){
    const p=await browser.newPage({viewport:{width:390,height:844}});const errors=[];p.on('pageerror',e=>errors.push(e.message));await p.route(/\/assets\/js\/supabase-client\.js$/,route=>route.fulfill({contentType:'text/javascript',body:mockModule('owner',false)}));await p.route('https://cdn.jsdelivr.net/**',route=>route.fulfill({contentType:'text/javascript',body:'window.supabase=window.supabase||{};'}));await p.goto(base+'/'+pageName,{waitUntil:'networkidle'});
    const controls=await p.locator('button, input, select, textarea, a[href]').evaluateAll(nodes=>nodes.filter(n=>n.getClientRects().length).map(n=>({tag:n.tagName,id:n.id,label:(n.textContent||n.getAttribute('aria-label')||n.getAttribute('placeholder')||'').trim().slice(0,80),disabled:!!n.disabled})));
    const ids=await p.locator('[id]').evaluateAll(nodes=>nodes.map(n=>n.id));assert.equal(new Set(ids).size,ids.length,pageName+' duplicate IDs');
    const dimensions=await p.evaluate(()=>({width:innerWidth,scroll:document.documentElement.scrollWidth}));console.log('OPERATOR AUDIT '+JSON.stringify({page:pageName,controls,dimensions,errors}));
    assert.deepEqual(errors,[],pageName+' runtime errors');await p.close();
  }
  async function fixturePage(fixture){
    const p=await browser.newPage({viewport:{width:1280,height:900}});const errors=[];p.on('pageerror',e=>errors.push(e.message));
    await p.route(/\/assets\/js\/supabase-client\.js$/,route=>route.fulfill({contentType:'text/javascript',body:mockModule('owner',false,fixture)}));
    await p.route('https://cdn.jsdelivr.net/**',route=>route.fulfill({contentType:'text/javascript',body:'window.supabase=window.supabase||{};'}));
    await p.goto(base+'/operator-calendar.html',{waitUntil:'networkidle'});return {p,errors};
  }
  {
    const {p,errors}=await fixturePage('experiences');
    assert.equal(await p.locator('#calendarMode').inputValue(),'schedule');
    const listings=await p.locator('#listingSelect option').evaluateAll(options=>options.map(o=>o.value));
    assert.deepEqual(listings.sort(),['experience-a','experience-b'],'service calendars include excursions and conservation, not draft revisions');
    await p.locator('#listingSelect').selectOption('experience-b');
    assert.deepEqual(errors,[],errors.join('\n'));await p.close();
  }
  {
    const {p,errors}=await fixturePage('rooms');
    const date=await p.locator('#rangeStart').inputValue();
    await p.getByRole('button',{name:'Edit Garden Suite '+date,exact:true}).click();
    assert.equal(await p.locator('#roomSelect').inputValue(),'room-b');
    assert.equal(await p.locator('#ratePlanSelect').inputValue(),'');
    assert.equal(await p.locator('#sellableQuantity').inputValue(),'3');
    assert.equal(await p.locator('#priceOverride').inputValue(),'125');
    await p.getByRole('button',{name:'Edit Garden Suite / Breakfast '+date,exact:true}).click();
    assert.equal(await p.locator('#roomSelect').inputValue(),'room-b');
    assert.equal(await p.locator('#ratePlanSelect').inputValue(),'rate-b');
    assert.equal(await p.locator('#priceOverride').inputValue(),'155');
    assert.equal(await p.locator('#sellableQuantity').isVisible(),false,'rate plan cannot change room stock');
    await p.locator('#priceOverride').fill('165');
    await p.locator('#saveCalendarRange').click();
    await p.waitForFunction(()=>window.__operatorTestCalls.some(c=>c.name==='operator_set_room_calendar_range'));
    const call=await p.evaluate(()=>window.__operatorTestCalls.find(c=>c.name==='operator_set_room_calendar_range').payload);
    assert.equal(call.p_room_id,'room-b');assert.equal(call.p_rate_plan_id,'rate-b');assert.equal(call.p_price_override,165);assert.equal(call.p_sellable_quantity,null);assert.equal(call.p_minimum_stay,3);assert.equal(call.p_stop_sell,true);
    await p.waitForFunction(()=>!document.querySelector('#saveCalendarRange').disabled);
    await p.locator('#roomSelect').selectOption('room-a');
    assert.equal(await p.locator('#priceOverride').inputValue(),'','previous room price must not carry forward');
    assert.deepEqual(errors,[]);await p.close();console.log('Calendar room and rate-plan save workflow passed.');
  }
  {
    const {p,errors}=await fixturePage('transport');
    assert.equal(await p.locator('#calendarMode').inputValue(),'schedule');
    for(const id of ['rangeStart','rangeEnd','priceOverride','sellableQuantity','saveCalendarRange'])assert.equal(await p.locator('#'+id).isVisible(),false,id+' must be absent for transport');
    assert.equal(await p.locator('#scheduleExceptionPanel').count(),0,'there must be one departure editor, not conflicting panels');
    await p.locator('#calendarTable').getByRole('button',{name:/^Bookings /}).click();
    const bookingDialog=p.locator('dialog[open]');await bookingDialog.getByText('Test Visit Baa Guest',{exact:true}).waitFor();
    assert.ok(await bookingDialog.getByText('2 Visit Baa',{exact:false}).count());
    await bookingDialog.getByLabel('Lead passenger').fill('QA Walk-in Guest');
    await bookingDialog.getByLabel('Seats',{exact:true}).fill('4');
    await bookingDialog.getByLabel('Source',{exact:true}).selectOption('walk_in');
    await bookingDialog.getByLabel('Reference (optional)').fill('WALK-001');
    await bookingDialog.getByRole('button',{name:'Reserve seats'}).click();
    await bookingDialog.getByText('QA Walk-in Guest',{exact:true}).waitFor();
    await bookingDialog.getByText('8 available · 2 Visit Baa · 4 external · 1 held',{exact:true}).waitFor();
    await p.waitForFunction(()=>document.getElementById('externalToday').textContent==='4');
    const add=await p.evaluate(()=>window.__operatorTestCalls.find(c=>c.name==='operator_create_external_transport_booking').payload);
    assert.equal(add.p_seats,4);assert.equal(add.p_departure_id,'departure-a');assert.equal(add.p_reference,'WALK-001');
    p.once('dialog',d=>d.accept());
    await bookingDialog.getByRole('button',{name:'Cancel booking'}).click();
    await bookingDialog.getByText('12 available · 2 Visit Baa · 0 external · 1 held',{exact:true}).waitFor();
    await p.waitForFunction(()=>document.getElementById('externalToday').textContent==='0');
    await bookingDialog.getByRole('button',{name:'Done'}).click();
    console.log('Transport external booking, seat totals, manifest and cancellation workflow passed.');
    await p.locator('#calendarTable button').first().click();
    const modal=p.locator('dialog[open]');await modal.waitFor();
    assert.equal(await modal.getByLabel('Internal note').inputValue(),'Existing note');
    assert.equal(await modal.getByLabel('Departure time').isDisabled(),true,'booked departure time must not change');
    assert.equal(await modal.getByLabel('Total seats').getAttribute('min'),'3');
    await modal.getByLabel('Total seats').fill('18');
    await modal.getByLabel('Close departure to new bookings').check();
    await modal.getByRole('button',{name:'Save departure'}).click();
    await modal.waitFor({state:'detached'});
    const call=await p.evaluate(()=>window.__operatorTestCalls.find(c=>c.name==='operator_upsert_schedule_exception').payload);
    assert.equal(call.p_override_capacity,18);assert.equal(call.p_is_cancelled,true);assert.equal(call.p_note,'Existing note');
    await p.locator('[data-rule-edit]').click();await p.locator('#cancelScheduleEdit').click();assert.equal(await p.locator('#scheduleRuleForm').getAttribute('data-edit-id'),null);
    await p.locator('[data-rule-toggle]').click();await p.waitForFunction(()=>window.__operatorTestCalls.some(c=>c.name==='operator_set_schedule_rule_state'));
    assert.deepEqual(errors,[]);await p.close();console.log('Transport departure, note preservation, capacity and schedule pause workflow passed.');
  }
  console.log('Operator V2 browser smoke tests passed for Owner, Reservations, Content and Finance roles.');
}finally{await browser.close();await new Promise((resolve)=>server.close(resolve));}

