import { ipNetwork } from '../../supabase/functions/booking-gateway/core.mjs';
// Deploy only on Cloudflare Workers. CF-Connecting-IP is platform-provided on
// incoming visitor requests. Never forward a caller's claimed IP/secret.
export default {
  async fetch(request,env){
    const origin=request.headers.get('Origin')||'';
    const permitted=(env.BOOKING_ALLOWED_ORIGINS||'').split(',').map(s=>s.trim()).filter(Boolean);
    if(!permitted.includes(origin))return new Response('Origin not allowed',{status:403});
    const cors={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Allow-Headers':'Content-Type, Authorization','Access-Control-Expose-Headers':'Retry-After','Vary':'Origin','Cache-Control':'no-store'};
    if(request.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
    const fail=(status,error)=>new Response(JSON.stringify({error}),{status,headers:{...cors,'Content-Type':'application/json'}});
    if(request.method!=='POST')return fail(405,'Method not allowed');
    if(!env.BOOKING_GATEWAY_URL||!env.BOOKING_PROXY_SECRET||env.BOOKING_PROXY_SECRET.length<32)return fail(503,'Booking security is unavailable.');
    const ip=request.headers.get('CF-Connecting-IP');
    const network=ipNetwork(ip);
    if(!network)return fail(403,'Booking security gateway required.');
    // Bound all HTTP attempts, including unverified lookup and retry traffic.
    // This ingress limit is supplementary; durable booking quotas are in SQL.
    if(!env.BOOKING_INGRESS_LIMIT)return fail(503,'Booking security is unavailable.');
    try{
      const {success}=await env.BOOKING_INGRESS_LIMIT.limit({key:network});
      if(!success)return new Response(JSON.stringify({error:'Too many booking requests. Please try again later.',code:'rate_limited'}),{status:429,headers:{...cors,'Content-Type':'application/json','Retry-After':'60'}});
    }catch{return fail(503,'Booking security is temporarily unavailable. Please try again.');}
    if(Number(request.headers.get('Content-Length'))>32768)return fail(413,'Booking submission is too large.');
    if(!request.body)return fail(400,'Invalid booking submission.');
    const reader=request.body.getReader();const chunks=[];let size=0;
    try{
      for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>32768){await reader.cancel();return fail(413,'Booking submission is too large.');}chunks.push(value);}
      const body=new Uint8Array(size);let offset=0;for(const bytes of chunks){body.set(bytes,offset);offset+=bytes.length;}
      const headers=new Headers({'Content-Type':'application/json','X-Booking-Proxy-Secret':env.BOOKING_PROXY_SECRET,'X-Booking-Client-IP':ip});
      const bearer=request.headers.get('Authorization');if(bearer!==null)headers.set('Authorization',bearer);
      // Older Workerd compatibility dates reject redirect:'error' before
      // making any request. Manual mode never follows a redirect; explicitly
      // reject all 3xx responses to protect the proxy secret and user token.
      const upstream=await fetch(env.BOOKING_GATEWAY_URL,{method:'POST',headers,body,redirect:'manual',signal:AbortSignal.timeout(30000)});
      if(upstream.status>=300&&upstream.status<400){await upstream.body?.cancel().catch(()=>{});return fail(503,'Booking security is temporarily unavailable. Please try again.');}
      const responseHeaders={...cors,'Content-Type':'application/json'};
      const retry=upstream.headers.get('Retry-After');if(retry)responseHeaders['Retry-After']=retry;
      return new Response(upstream.body,{status:upstream.status,headers:responseHeaders});
    }catch{return fail(503,'Booking security is temporarily unavailable. Please try again.');}
  }
};
