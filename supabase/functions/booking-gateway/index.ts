import { createClient } from 'npm:@supabase/supabase-js@2';
import { processBooking, isCaptchaVerified } from './core.mjs';

const env=(name:string)=>Deno.env.get(name)||'';
const url=env('SUPABASE_URL'), anon=env('SUPABASE_ANON_KEY'), serverKey=env('SUPABASE_SERVICE_ROLE_KEY');
const proxySecret=env('BOOKING_PROXY_SECRET'), rateSecret=env('BOOKING_RATE_LIMIT_SECRET');
const turnstileSecret=env('TURNSTILE_SECRET_KEY');
const hostnames=new Set(env('TURNSTILE_ALLOWED_HOSTNAMES').split(',').map(s=>s.trim().toLowerCase()).filter(Boolean));
const encoder=new TextEncoder();
const configured=!!(url&&anon&&serverKey&&proxySecret.length>=32&&rateSecret.length>=32&&turnstileSecret&&hostnames.size);
const admin=configured?createClient(url,serverKey,{auth:{persistSession:false,autoRefreshToken:false}}):null;
const auth=configured?createClient(url,anon,{auth:{persistSession:false,autoRefreshToken:false}}):null;
const hmac=configured?crypto.subtle.importKey('raw',encoder.encode(rateSecret),{name:'HMAC',hash:'SHA-256'},false,['sign']):null;
const json=(status:number,body:unknown,extra:Record<string,string>={})=>new Response(JSON.stringify(body),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store',...extra}});
function equalSecret(a:string,b:string) {
  const x=encoder.encode(a),y=encoder.encode(b);
  if(x.length!==y.length)return false;
  let diff=0;for(let i=0;i<x.length;i++)diff|=x[i]^y[i];return diff===0;
}
Deno.serve(async request=>{
  if(request.method!=='POST')return json(405,{error:'Method not allowed'});
  if(!configured||!admin||!auth||!hmac)return json(503,{error:'Booking security is not configured. Please try again later.'});
  if(!equalSecret(request.headers.get('x-booking-proxy-secret')||'',proxySecret))return json(403,{error:'Booking security gateway required.'});
  try {
    const raw=await request.text();
    if(encoder.encode(raw).length>32768)return json(413,{error:'Booking submission is too large.'});
    let input;try{input=JSON.parse(raw);}catch{return json(400,{error:'Invalid booking submission.'});}
    const result=await processBooking(input,{trustedProxy:true,ip:request.headers.get('x-booking-client-ip'),authorization:request.headers.get('authorization')},{
      async verifyUser(token:string){
        const {data,error}=await auth.auth.getUser(token);
        if(error)return null;
        return data.user?.id?{id:data.user.id}:null;
      },
      async digest(value:string){
        const hash=await crypto.subtle.sign('HMAC',await hmac,encoder.encode(value));
        return [...new Uint8Array(hash)].map(x=>x.toString(16).padStart(2,'0')).join('');
      },
      async rpc(name:string,args:Record<string,unknown>){
        const {data,error}=await admin.rpc(name,args);
        if(error)throw Object.assign(new Error('Booking could not be completed.'),{businessMessage:error.code==='P0001'?error.message:null});
        return data;
      },
      async verifyCaptcha(token:string,ip:string){
        const response=await fetch('https://challenges.cloudflare.com/turnstile/v0/siteverify',{
          method:'POST',headers:{'Content-Type':'application/json'},
          body:JSON.stringify({secret:turnstileSecret,response:token,remoteip:ip}),signal:AbortSignal.timeout(10000)
        });
        if(!response.ok)throw new Error('Security verification unavailable');
        const data=await response.json();
        return isCaptchaVerified(data,hostnames);
      }
    });
    return json(result.status,result.body,'retryAfter' in result?{'Retry-After':String(result.retryAfter)}:{});
  } catch(error){
    // No guest details, Auth credentials, CAPTCHA tokens or secrets are logged.
    const message=(error as {businessMessage?:string})?.businessMessage;
    return message?json(422,{error:message,code:'booking_validation'}):json(503,{error:'Booking submission could not be checked. Please try again with the same booking details.',code:'retry'});
  }
});
