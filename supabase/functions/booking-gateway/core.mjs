// Runtime-independent handler; dependencies are injected for regression tests.
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const singleFields = new Set(['p_listing_id','p_availability_id','p_room_id','p_rate_plan_id','p_requested_date','p_check_out_date','p_requested_time','p_adults','p_children','p_rooms','p_guest_full_name','p_guest_email','p_guest_phone','p_guest_message','p_optional_component_ids','p_pickup_location_id','p_dropoff_location_id']);
const object = x => x && typeof x === 'object' && !Array.isArray(x);
const error = (status,message,code) => ({status,body:{error:message,code}});
const stateError = state => state==='conflict'
  ? error(409,'This submission key belongs to a different request. Review your booking and start a new submission.','key_conflict')
  : error(428,'Complete the booking security check.','captcha_required');

export function validSubmission(input) {
  if (!object(input)||Object.keys(input).some(k=>!['kind','idempotencyKey','payload','captchaToken'].includes(k))) return false;
  const {kind,idempotencyKey,payload,captchaToken}=input;
  if (typeof idempotencyKey!=='string'||!uuid.test(idempotencyKey)||!object(payload)||![undefined,null].includes(captchaToken)&&
      (typeof captchaToken!=='string'||captchaToken.length>2048||!captchaToken)) return false;
  if (kind==='trip') return Object.keys(payload).length===1&&typeof payload.p_trip_id==='string'&&uuid.test(payload.p_trip_id);
  if (kind!=='single'||Object.keys(payload).some(k=>!singleFields.has(k))) return false;
  if (typeof payload.p_listing_id!=='string'||!uuid.test(payload.p_listing_id)||typeof payload.p_guest_email!=='string'||payload.p_guest_email.length>254||
      !/^\S+@\S+\.\S+$/.test(payload.p_guest_email.trim())) return false;
  return Object.entries(payload).every(([k,v])=>{
    if(k==='p_optional_component_ids') return Array.isArray(v)&&v.length<=100&&v.every(x=>typeof x==='string'&&uuid.test(x));
    if(v===null) return true;
    if(['p_adults','p_children','p_rooms'].includes(k)) return Number.isSafeInteger(v)&&v>=0&&v<=10000;
    if(k.endsWith('_id')) return typeof v==='string'&&uuid.test(v);
    return typeof v==='string'&&v.length<=3000;
  });
}
export function ipNetwork(raw) {
  // Header is supplied by the authenticated Cloudflare ingress, not the caller.
  if(typeof raw!=='string') return null;
  if(/^\d{1,3}(\.\d{1,3}){3}$/.test(raw)&&raw.split('.').every(x=>Number(x)<=255))
    return raw.split('.').map(Number).join('.');
  if(!/^[0-9a-f:]+$/i.test(raw)||!raw.includes(':')) return null;
  try {
    const canonical=new URL('http://['+raw+']/').hostname.slice(1,-1);
    const [left,right]=canonical.split('::');
    const a=left?left.split(':'):[],b=right?right.split(':'):[];
    const full=right===undefined?a:[...a,...Array(8-a.length-b.length).fill('0'),...b];
    if(full.length!==8) return null;
    return full.slice(0,4).map(x=>parseInt(x,16).toString(16)).join(':')+'::/64';
  } catch {return null;}
}

export function isCaptchaVerified(response, allowedHostnames) {
  return response?.success===true&&response.action==='booking'&&typeof response.hostname==='string'&&allowedHostnames.has(response.hostname.toLowerCase());
}

export async function processBooking(input, context, deps) {
  if(!validSubmission(input)) return error(400,'Invalid booking submission. Check your details and try again.','invalid_input');
  if(!context.trustedProxy||!ipNetwork(context.ip)) return error(403,'Booking security gateway is unavailable.','untrusted_ingress');
  let actor=null;
  if(context.authorization!==null&&context.authorization!==undefined){
    const match=/^Bearer (\S+)$/i.exec(context.authorization);
    if(!match) return error(401,'Your session is invalid. Please sign in again.','invalid_session');
    actor=await deps.verifyUser(match[1]);
    if(!actor||!uuid.test(actor.id||'')) return error(401,'Your session is invalid. Please sign in again.','invalid_session');
  }
  if(input.kind==='trip'&&!actor) return error(401,'Sign in to request your saved trip.','sign_in_required');
  const args={p_key:input.idempotencyKey,p_actor:actor?.id??null,p_kind:input.kind,p_payload:input.payload};
  let state=await deps.rpc('booking_gateway_lookup',args);
  if(state.state==='completed') return {status:200,body:{data:state.result}};
  if(state.state==='conflict') return stateError(state.state);
  if(state.state==='needs_captcha'){
    if(!input.captchaToken) return stateError(state.state);
    const network=ipNetwork(context.ip);
    const ipDigest=await deps.digest('ip:'+network);
    const identity=actor?'account:'+actor.id:'guest:'+network+':'+input.payload.p_guest_email.trim().toLowerCase();
    const quota=await deps.rpc('booking_gateway_attempt',{p_ip_digest:ipDigest,p_identity_digest:await deps.digest(identity),p_authenticated:!!actor});
    if(!quota.allowed) return {...error(429,'Too many booking requests. Please try again later.','rate_limited'),retryAfter:quota.retry_after};
    if(!await deps.verifyCaptcha(input.captchaToken,context.ip))
      return error(422,'Security check expired or failed. Please try again.','captcha_invalid');
    state=await deps.rpc('booking_gateway_authorize',args);
  }
  if(state.state==='completed') return {status:200,body:{data:state.result}};
  if(state.state!=='verified') return stateError(state.state);
  state=await deps.rpc('booking_gateway_submit',args);
  return state.state==='completed'?{status:200,body:{data:state.result}}:stateError(state.state);
}
