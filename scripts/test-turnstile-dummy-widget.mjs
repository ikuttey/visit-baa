import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {chromium} from 'playwright';
import {browserLaunchOptions} from './browser-launch-options.mjs';
// No account or real credentials. Actual public Cloudflare dummy widget only.
const server=createServer((req,res)=>{
 res.writeHead(200,{'Content-Type':'text/html'});
 res.end('<!doctype html><title>Local Turnstile dummy test</title><div id="captcha"></div><script src="https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit"></script>');
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
let browser;
try{
 browser=await chromium.launch(browserLaunchOptions());
 const page=await browser.newPage();
 await page.goto('http://127.0.0.1:'+server.address().port);
 await page.waitForFunction(()=>window.turnstile,{timeout:30000});
 const token=await page.evaluate(()=>new Promise((resolve,reject)=>{
  const timer=setTimeout(()=>reject(new Error('Dummy widget challenge timed out')),40000);
  turnstile.render('#captcha',{sitekey:'1x00000000000000000000AA',action:'booking',callback:token=>{clearTimeout(timer);resolve(token)},'error-callback':code=>{clearTimeout(timer);reject(new Error('Dummy widget error '+code));}});
 }));
 assert.equal(token,'XXXX.DUMMY.TOKEN.XXXX');
 console.log('PASS: actual Cloudflare widget rendered and returned documented dummy token. No live bot detection tested.');
}finally{await browser?.close();await new Promise(resolve=>server.close(resolve));}
