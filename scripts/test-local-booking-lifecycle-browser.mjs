import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {readFile} from 'node:fs/promises';
import {execFileSync} from 'node:child_process';
import path from 'node:path';
import {chromium} from 'playwright';
import {browserLaunchOptions} from './browser-launch-options.mjs';
const {API_URL,QA_PASSWORD}=process.env;
assert.equal(API_URL,'http://127.0.0.1:54321');
assert.ok(QA_PASSWORD);
assert.ok((await readFile('config.js','utf8')).includes(API_URL),'Local browser configuration required');
const sql=(query)=>execFileSync('docker',['exec','supabase_db_visit-baa','psql','-U','postgres','-d','postgres','-At','-v','ON_ERROR_STOP=1','-c',query],{encoding:'utf8'}).trim();
const [listing,room,arrival,departure]=sql(`select l.id,r.id,(now() at time zone 'Indian/Maldives')::date+14,(now() at time zone 'Indian/Maldives')::date+16 from public.listings l join public.accommodation_rooms r on r.listing_id=l.id where l.title='QA browser lifecycle room'`).split('|');
assert.match(listing,/^[0-9a-f-]{36}$/);assert.match(room,/^[0-9a-f-]{36}$/);
const current=()=>sql(`select available_quantity,held_quantity,booked_quantity from public.room_availability where room_id='${room}' and available_date>='${arrival}' and available_date<'${departure}' order by available_date`);
const verifyInventory=(expected)=>assert.equal(current(),[expected,expected].join('\n'));
const mime={'.html':'text/html','.js':'text/javascript','.mjs':'text/javascript','.css':'text/css','.jpg':'image/jpeg','.png':'image/png','.svg':'image/svg+xml'};
const root=process.cwd();
const server=createServer(async(req,res)=>{try{const file=path.resolve(root,'.'+decodeURIComponent(new URL(req.url,'http://127.0.0.1').pathname));if(!file.startsWith(root+path.sep))throw Error();res.writeHead(200,{'Content-Type':mime[path.extname(file)]||'application/octet-stream'});res.end(await readFile(file));}catch{if(!res.headersSent)res.writeHead(404);res.end();}});
await new Promise(resolve=>server.listen(8790,'127.0.0.1',resolve));
const base='http://127.0.0.1:8790';
let browser;
try{
 browser=await chromium.launch(browserLaunchOptions());
 const traveler=await browser.newPage({viewport:{width:390,height:844}});
 const owner=await browser.newPage({viewport:{width:1366,height:900}});
 const diagnostics=[];
 for(const page of [traveler,owner]){
   page.on('console',m=>{if(m.type()==='error')diagnostics.push({type:'console',message:m.text()});});
   page.on('pageerror',e=>diagnostics.push({type:'pageerror',message:e.message}));
   page.on('response',async res=>{if(/booking-gateway|booking-proxy|\/functions\/v1\//.test(res.url())){
     const entry={type:'gateway',url:res.url().split('?')[0],status:res.status()};diagnostics.push(entry);
     try{entry.body=(await res.text()).slice(0,2000);}catch{}
   }});
 }
 // The browser exercises the real UI/Auth/Worker/Edge/DB. Only the third-party
 // provider is simulated here; the public real dummy endpoint is tested separately.
 await traveler.route('https://challenges.cloudflare.com/turnstile/v0/api.js**',route=>route.fulfill({contentType:'text/javascript',body:'window.turnstile={render(node,options){const b=document.createElement("button");b.textContent="Complete local test challenge";b.onclick=()=>options.callback("local-fixture-"+crypto.randomUUID());node.append(b);return node},remove(node){node.replaceChildren()}}'}));
 async function login(page,email){
   await page.goto(base+'/login.html');
   await page.locator('#email').fill(email);await page.locator('#password').fill(QA_PASSWORD);
   await page.locator('#loginForm button[type=submit]').click();
   await page.waitForURL(url=>!url.pathname.endsWith('login.html'),{timeout:30000});
 }
 await login(traveler,'qa-browser-traveler@example.invalid');await login(owner,'qa-browser-owner@example.invalid');
 verifyInventory('4|0|0');
 await traveler.goto(base+'/listing.html?id='+listing+'&checkin='+arrival+'&checkout='+departure+'&adults=2&rooms=1');
 await traveler.getByRole('button',{name:'Send booking enquiry'}).click();
 await traveler.locator('#guestName').fill('QA browser traveler');await traveler.locator('#guestEmail').fill('qa-browser-traveler@example.invalid');await traveler.locator('#guestPhone').fill('+960 7770001');
 await traveler.locator('#enquiryForm button[type=submit]').click();
 try{
   await traveler.getByRole('button',{name:'Complete local test challenge'}).click({timeout:30000});
 }catch(error){
   const state=await traveler.evaluate(()=>({
     messages:[...document.querySelectorAll('[role="alert"],[aria-live],#enquiryMessage,#bookingMessage')].map(e=>e.innerText),
     invalid:[...document.querySelectorAll('#enquiryForm :invalid')].map(e=>({id:e.id,name:e.name,message:e.validationMessage})),
     formText:document.querySelector('#enquiryForm')?.innerText,
     bodyText:document.body.innerText.slice(-6000)
   }));
   console.error('LOCAL BOOKING DIAGNOSTICS',JSON.stringify({state,diagnostics}));
   throw error;
 }
 await traveler.getByText(/Enquiry sent. Reference|Request sent - not confirmed yet/).waitFor({timeout:30000});
 const [booking,reference]=sql(`select id,booking_reference from public.booking_enquiries where listing_id='${listing}'`).split('|');
 assert.match(booking,/^[0-9a-f-]{36}$/);assert.ok(reference);verifyInventory('4|0|0');
 await owner.goto(base+'/operator-reservations.html');
 await owner.getByText(reference,{exact:false}).first().click({timeout:30000});
 await owner.getByRole('button',{name:'Accept booking',exact:true}).click();
 await owner.getByRole('button',{name:'Confirm booking',exact:true}).waitFor({timeout:30000});
 assert.equal(sql(`select status from public.booking_enquiries where id='${booking}'`),'accepted');verifyInventory('3|1|0');
 await owner.getByRole('button',{name:'Confirm booking',exact:true}).click();
 await owner.getByRole('button',{name:'Complete',exact:true}).waitFor({timeout:30000});
 assert.equal(sql(`select status from public.booking_enquiries where id='${booking}'`),'confirmed');verifyInventory('3|0|1');
 await traveler.goto(base+'/traveler-dashboard.html');
 const card=traveler.locator('.traveler-booking-card').filter({hasText:reference});
 traveler.on('dialog',d=>d.accept());
 await card.getByRole('button',{name:'Cancel',exact:true}).click({timeout:30000});
 await card.getByText(/cancelled/i).waitFor({timeout:30000});
 assert.equal(sql(`select status from public.booking_enquiries where id='${booking}'`),'cancelled');verifyInventory('4|0|0');
 console.log('PASS: actual local browser Auth, booking, accept, confirm, cancel, inventory on both nights. CAPTCHA provider simulated for this workflow.');
}finally{await browser?.close();await new Promise(resolve=>server.close(resolve));}
