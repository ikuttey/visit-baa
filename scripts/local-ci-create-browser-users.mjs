import assert from 'node:assert/strict';
const {API_URL,SERVICE_ROLE_KEY,QA_PASSWORD}=process.env;
assert.equal(API_URL,'http://127.0.0.1:54321');
assert.ok(SERVICE_ROLE_KEY&&QA_PASSWORD);
for(const [email,metadata] of [
 ['qa-browser-owner@example.invalid',{account_type:'operator',full_name:'QA browser owner',phone:'+960 7770000',business_name:'Visit Baa QA Browser Owner',registration_number:'LOCAL-BROWSER-REG',operator_category:'guesthouse_hotel',island:'Dharavandhoo',business_address:'Local test fixture only',description:'Synthetic accommodation business for local testing only.',accuracy_confirmed:true,terms_accepted:true}],
 ['qa-browser-traveler@example.invalid',{account_type:'traveler',full_name:'QA browser traveler',phone:'+960 7770001'}]
]){
 const response=await fetch(API_URL+'/auth/v1/admin/users',{method:'POST',headers:{apikey:SERVICE_ROLE_KEY,Authorization:'Bearer '+SERVICE_ROLE_KEY,'Content-Type':'application/json'},body:JSON.stringify({email,password:QA_PASSWORD,email_confirm:true,user_metadata:metadata})});
 assert.ok(response.ok,'Local Auth user creation failed: '+response.status);
}
console.log('Two disposable local Auth users created.');
