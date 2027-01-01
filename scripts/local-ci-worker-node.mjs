// Local CI fallback only. Runs the unmodified Worker request handler in Node,
// with a simulated Cloudflare IP header and local, in-memory rate-limit binding.
// Never deploy or execute against hosted services.
import {createServer} from 'node:http';
import {Readable} from 'node:stream';
import assert from 'node:assert/strict';
import worker from '../edge/booking-proxy/worker.mjs';
assert.equal(process.env.API_URL,'http://127.0.0.1:54321');
assert.ok(process.env.BOOKING_PROXY_SECRET?.length>=32);
const counters=new Map();
const env={
 BOOKING_GATEWAY_URL:process.env.API_URL+'/functions/v1/booking-gateway',
 BOOKING_ALLOWED_ORIGINS:'http://127.0.0.1:8790',
 BOOKING_PROXY_SECRET:process.env.BOOKING_PROXY_SECRET,
 BOOKING_INGRESS_LIMIT:{async limit({key}){const now=Date.now(),window=Math.floor(now/60000);let record=counters.get(key);if(!record||record.window!==window){record={window,count:0};counters.set(key,record);}return {success:++record.count<=60};}}
};
createServer(async(req,res)=>{
 try{
  const headers=new Headers(req.headers);headers.set('CF-Connecting-IP','127.0.0.1');
  const request=new Request('http://127.0.0.1:8787'+req.url,{method:req.method,headers,...(['GET','HEAD'].includes(req.method)?{}:{body:Readable.toWeb(req),duplex:'half'})});
  const response=await worker.fetch(request,env);
  res.writeHead(response.status,Object.fromEntries(response.headers));
  res.end(Buffer.from(await response.arrayBuffer()));
 }catch{res.writeHead(500);res.end('Local Worker adapter error');}
}).listen(8788,'127.0.0.1',()=>console.log('Local Node Worker-handler adapter started; native Cloudflare rate-limiter NOT verified.'));
