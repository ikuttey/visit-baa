import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {spawn} from 'node:child_process';
import {writeFile,readFile,rm} from 'node:fs/promises';
import {randomBytes} from 'node:crypto';
// Isolated native Wrangler emulator only. Upstream is a local test fixture;
// no Supabase account, secrets, paid service, or deployment used.
assert.equal(process.env.GITHUB_ACTIONS,'true');
const secret=randomBytes(32).toString('hex');console.log('::add-mask::'+secret);
let redirected=0;
const upstream=createServer(async(req,res)=>{
 if(req.url==='/unexpected'){redirected++;res.writeHead(200);res.end('unexpected');return;}
 assert.equal(req.headers['x-booking-proxy-secret'],secret);
 assert.equal(req.headers['x-booking-client-ip'],'127.0.0.1');
 let body='';for await(const part of req)body+=part;
 if(body==='{"redirect":true}'){res.writeHead(302,{Location:'http://127.0.0.1:8792/unexpected'});res.end();return;}
 res.writeHead(400,{'Content-Type':'application/json'});res.end('{"error":"Invalid test submission"}');
});
await new Promise(resolve=>upstream.listen(8792,'127.0.0.1',resolve));
const dir='edge/booking-proxy/',config=dir+'wrangler-native-qa.toml',entry=dir+'worker-native-qa.mjs',vars=dir+'.dev.vars';
const original=await readFile(dir+'wrangler.toml','utf8');
await writeFile(config,original.replace('main = "worker.mjs"','main = "worker-native-qa.mjs"'));
await writeFile(entry,`import worker from './worker.mjs';export default {fetch(request,env){const headers=new Headers(request.headers);headers.set('CF-Connecting-IP','127.0.0.1');return worker.fetch(new Request(request,{headers}),env);}};`);
await writeFile(vars,`BOOKING_GATEWAY_URL=http://127.0.0.1:8792/gateway\nBOOKING_ALLOWED_ORIGINS=http://127.0.0.1:8790\nBOOKING_PROXY_SECRET=${secret}\n`,{flag:'wx'});
const child=spawn('npx',['--yes','wrangler@4.177.0','dev','--local','--ip','127.0.0.1','--port','8787','--config',config],{env:{...process.env,WRANGLER_SEND_METRICS:'false'},stdio:['ignore','pipe','pipe'],detached:true});
let output='';child.stdout.on('data',s=>output+=s);child.stderr.on('data',s=>output+=s);
try{
 const send=(body)=>fetch('http://127.0.0.1:8787',{method:'POST',headers:{Origin:'http://127.0.0.1:8790','Content-Type':'application/json'},body});
 let response;
 for(let i=0;i<90;i++){
   try{response=await send('{}');if(response.status===400)break;if(response.status===503)throw Error('Native Worker returns 503');}catch(error){if(error.message==='Native Worker returns 503')throw error;}
   await new Promise(resolve=>setTimeout(resolve,1000));
 }
 assert.equal(response?.status,400);console.log('PASS native Workerd forward path under existing compatibility date.');
 const redirect=await send('{"redirect":true}');
 assert.equal(redirect.status,503);assert.equal(redirect.headers.get('Location'),null);assert.equal(redirected,0);console.log('PASS native Worker rejected upstream redirect without forwarding the secret or contacting redirect target.');
 let limited=false;
 for(let i=0;i<70;i++){const result=await send('{}');if(result.status===429){assert.equal(result.headers.get('Retry-After'),'60');limited=true;break;}assert.equal(result.status,400);}
 assert.ok(limited);console.log('PASS native Wrangler local rate-limiter 429 and Retry-After 60.');
}catch(error){console.error(output.split('\n').slice(-25).join('\n'));throw error;}
finally{try{process.kill(-child.pid,'SIGTERM');}catch{}await Promise.all([config,entry,vars].map(file=>rm(file,{force:true})));await new Promise(resolve=>upstream.close(resolve));}
