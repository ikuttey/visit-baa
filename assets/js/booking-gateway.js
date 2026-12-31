import { requireSupabase } from './supabase-client.js';

let scriptPromise;
function loadTurnstile(){
  if(window.turnstile)return Promise.resolve(window.turnstile);
  if(!scriptPromise){
    scriptPromise=new Promise((resolve,reject)=>{
      const script=document.createElement('script');
      script.src='https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
      script.async=true;
      const timer=setTimeout(()=>{script.remove();reject(new Error('Security check could not load. Please try again.'));},20000);
      script.onload=()=>{clearTimeout(timer);if(window.turnstile)resolve(window.turnstile);else{script.remove();reject(new Error('Security check could not load. Please try again.'));}};
      script.onerror=()=>{clearTimeout(timer);script.remove();reject(new Error('Security check could not load. Please try again.'));};
      document.head.append(script);
    }).catch(error=>{scriptPromise=null;throw error;});
  }
  return scriptPromise;
}
async function getCaptcha(siteKey){
  if(!siteKey)throw new Error('Booking security is not configured. Please try again later.');
  const turnstile=await loadTurnstile();
  return new Promise((resolve,reject)=>{
    const dialog=document.createElement('dialog');dialog.className='inspection-dialog';dialog.setAttribute('aria-labelledby','bookingSecurityTitle');
    const heading=document.createElement('h2');heading.id='bookingSecurityTitle';heading.textContent='Booking security check';
    const description=document.createElement('p');description.textContent='Complete this check once to send your booking request(s).';
    const widget=document.createElement('div');
    const cancel=document.createElement('button');cancel.type='button';cancel.className='button secondary';cancel.textContent='Cancel';
    dialog.append(heading,description,widget,cancel);document.body.append(dialog);
    let id,finished=false;
    const finish=(failure,token)=>{
      if(finished)return;finished=true;
      if(id!==undefined)turnstile.remove(id);
      if(dialog.open)dialog.close();dialog.remove();
      failure?reject(new Error(failure)):resolve(token);
    };
    cancel.addEventListener('click',()=>finish('Booking security check cancelled. You can try again.'));
    dialog.addEventListener('cancel',event=>{event.preventDefault();finish('Booking security check cancelled. You can try again.');});
    try{
      dialog.showModal();
      id=turnstile.render(widget,{sitekey:siteKey,action:'booking',size:'flexible',
        callback:token=>finish(null,token),
        'error-callback':()=>{finish('Security check failed. Please try again.');return true;},
        'expired-callback':()=>finish('Security check expired. Please try again.'),
        'timeout-callback':()=>finish('Security check timed out. Please try again.')});
      if(finished&&id!==undefined)turnstile.remove(id);
    }catch{finish('Security check could not start. Please try again.');}
  });
}
async function stableStorageKey(kind,payload,actor){
  const canonical=JSON.stringify(Object.fromEntries(Object.entries(payload).sort(([a],[b])=>a.localeCompare(b))));
  const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify([kind,actor||'guest',canonical])));
  return 'baa_protected_booking_'+[...new Uint8Array(bytes)].map(x=>x.toString(16).padStart(2,'0')).join('');
}
export async function submitProtectedBooking(kind,payload){
  const config=window.BAA_CONFIG||{};
  if(!config.bookingGatewayUrl)throw new Error('Booking security is not configured. Please try again later.');
  const gateway=new URL(config.bookingGatewayUrl);
  if(gateway.protocol!=='https:'&&!(gateway.protocol==='http:'&&['localhost','127.0.0.1'].includes(gateway.hostname)))throw new Error('Booking security is not configured correctly.');
  const {data,error}=await requireSupabase().auth.getSession();
  if(error)throw new Error('Your session could not be checked. Please try again.');
  const session=data.session;
  const storageKey=await stableStorageKey(kind,payload,session?.user?.id);
  // Store only opaque key + payload hash; never contact information or tokens.
  // Keep the key on network/validation failures so retried submissions cannot
  // create duplicate bookings. Remove only after a confirmed server result.
  let idempotencyKey;
  try{
    idempotencyKey=localStorage.getItem(storageKey)||crypto.randomUUID();
    localStorage.setItem(storageKey,idempotencyKey);
  }catch{throw new Error('Please allow browser storage to safely send and retry bookings.');}
  const headers={'Content-Type':'application/json'};
  if(session?.access_token)headers.Authorization='Bearer '+session.access_token;
  const send=async captchaToken=>{
    let response;
    try{response=await fetch(gateway,{method:'POST',headers,redirect:'error',signal:AbortSignal.timeout(45000),body:JSON.stringify({kind,idempotencyKey,payload,...(captchaToken?{captchaToken}:{})})});}
    catch{throw new Error('Booking submission could not be checked. Please retry with the same details.');}
    let result;try{result=await response.json();}catch{throw new Error('Booking security is temporarily unavailable. Please try again.');}
    return {response,result};
  };
  let {response,result}=await send();
  if(response.status===428&&result.code==='captcha_required'){
    const token=await getCaptcha(config.turnstileSiteKey);
    ({response,result}=await send(token));
  }
  if(!response.ok){
    if(response.status===429)throw new Error('Too many booking requests. Please try again later.');
    throw new Error(result.error||'Booking request failed. Please try again.');
  }
  if(!result.data)throw new Error('Booking response could not be checked. Please retry with the same details.');
  // If storage unexpectedly becomes inaccessible after the server commits,
  // still show the success; an uncleared key safely returns the cached result.
  try{if(localStorage.getItem(storageKey)===idempotencyKey)localStorage.removeItem(storageKey);}catch{}
  return result.data;
}
