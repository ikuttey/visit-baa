import {readFileSync} from 'node:fs';
import {randomBytes} from 'node:crypto';
import assert from 'node:assert/strict';
if(process.env.VISIT_BAA_LIVE_QA !== 'yes') throw Error('Explicit live QA opt-in required');
const email=process.env.VISIT_BAA_QA_EMAIL;
assert.match(email||'', /^portgasdikuttey\+visitbaa\d{3}@gmail\.com$/);
const config=readFileSync(new URL('../config.js',import.meta.url),'utf8');
const url=config.match(/supabaseUrl:\s*['"]([^'"]+)/)?.[1];
const key=config.match(/supabaseAnonKey:\s*['"]([^'"]+)/)?.[1];
assert.equal(url,'https://hwllwtnqehtsoiwzkskk.supabase.co');
assert.ok(key && !key.startsWith('sb_secret_'));
if(key.startsWith('eyJ')) assert.equal(JSON.parse(Buffer.from(key.split('.')[1],'base64url')).role,'anon');
else assert.ok(key.startsWith('sb_publishable_'));
const password=randomBytes(32).toString('base64url')+'Aa1!';
async function call(path,body,token){
 const response=await fetch(url+'/auth/v1/'+path,{method:body?'POST':'GET',headers:{apikey:key,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},...(body?{body:JSON.stringify(body)}:{})});
 const data=await response.json();
 if(!response.ok) throw Error('Auth '+path+' HTTP '+response.status+' '+(data.error_code||data.code||''));
 return data;
}
const signup=await call('signup',{email,password,data:{full_name:'Visit Baa QA '+email.match(/\d{3}/)[0],phone:'0000000',terms_accepted:true}});
if(!signup.access_token) throw Error('Signup did not return a session; stop for confirmation or existing account');
const login=await call('token?grant_type=password',{email,password});
const user=await call('user',null,login.access_token);
assert.equal(user.email,email);
console.log('Verified authenticated QA operator account: '+user.id+'; business registration NOT yet tested');
