import assert from 'node:assert/strict';
import {isCaptchaVerified} from '../supabase/functions/booking-gateway/core.mjs';
// Cloudflare's PUBLIC dummy credentials, never a real key or a production secret.
for(const [secret,expected,code] of [
 ['1x0000000000000000000000000000000AA',true,null],
 ['2x0000000000000000000000000000000AA',false,'invalid-input-response'],
 ['3x0000000000000000000000000000000AA',false,'timeout-or-duplicate']
]){
 const response=await fetch('https://challenges.cloudflare.com/turnstile/v0/siteverify',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({secret,response:'XXXX.DUMMY.TOKEN.XXXX'}),signal:AbortSignal.timeout(15000)});
 assert.equal(response.status,200);
 const result=await response.json();assert.equal(result.success,expected);
 if(code)assert.ok(result['error-codes']?.includes(code),'Unexpected dummy error');
 // Production validation also requires the configured hostname AND booking action.
 if(expected){assert.equal(result.hostname,'example.com');assert.equal(isCaptchaVerified(result,new Set(['localhost','127.0.0.1'])),false);console.log('Dummy provider returned success but strict production booking contract correctly rejected dummy hostname/action.');}
 else assert.equal(isCaptchaVerified(result,new Set(['localhost','127.0.0.1'])),false);
}
console.log('Cloudflare public Siteverify dummy pass/fail/duplicate test complete. This is not live bot detection or production hostname verification.');
