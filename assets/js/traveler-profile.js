// The contact number is not used for SMS authentication or authorization.
export function validateTravelerPhone(raw) {
  const phone=String(raw??'').trim();
  const digits=phone.replace(/\D/g,'');
  if(!/^\+?[0-9][0-9 ().-]*$/.test(phone)||phone.length>80||digits.length<7||digits.length>15)
    throw new Error('Enter a valid phone or WhatsApp number (7–15 digits, with country code if applicable).');
  return phone;
}
export async function signUpTraveler(client,{email,password,fullName,phone},redirect) {
  const result=await client.auth.signUp({email:email.trim(),password,options:{emailRedirectTo:redirect,data:{account_type:'traveler',full_name:fullName.trim(),phone:validateTravelerPhone(phone)}}});
  if(result.error)throw result.error;
  if(!result.data?.user)throw new Error('Traveler account could not be created.');
  return result.data;
}
export async function readTravelerProfile(client,userId) {
  const {data,error}=await client.from('profiles').select('id,full_name,phone').eq('id',userId).single();
  if(error)throw error;
  return data;
}
export async function saveTravelerProfile(client,userId,{fullName,phone}) {
  const name=String(fullName??'').trim();
  if(name.length<2||name.length>120)throw new Error('Enter your full name (2–120 characters).');
  const {data,error}=await client.from('profiles').update({full_name:name,phone:validateTravelerPhone(phone)}).eq('id',userId).select('id,full_name,phone').single();
  if(error)throw error;
  return data;
}
