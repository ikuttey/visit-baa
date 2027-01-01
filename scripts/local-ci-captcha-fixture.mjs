// Test-only external-provider fixture for the disposable GitHub runner. The
// application still enforces success, action, hostname, and single use.
// No real CAPTCHA/production secrets are used. Never deploy this fixture.
import {createServer} from 'node:http';
const used=new Set();
createServer(async(req,res)=>{
 let raw='';for await(const part of req)raw+=part;
 let input={};try{input=JSON.parse(raw);}catch{}
 const valid=req.method==='POST'&&req.url==='/siteverify'&&typeof input.response==='string'&&input.response.startsWith('local-fixture-')&&!used.has(input.response);
 if(valid)used.add(input.response);
 res.writeHead(200,{'Content-Type':'application/json'});
 res.end(JSON.stringify(valid?{success:true,hostname:'127.0.0.1',action:'booking'}:{success:false,'error-codes':['timeout-or-duplicate']}));
}).listen(8791,'0.0.0.0');
