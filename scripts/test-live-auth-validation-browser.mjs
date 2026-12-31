import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {browserLaunchOptions} from './browser-launch-options.mjs';
// Safe read-only verification: never allow a mutating HTTP request or send email.
// Supply an authorized deployment URL; never use a real account or password.
if(!process.env.VISIT_BAA_QA_URL)throw new Error('Set VISIT_BAA_QA_URL to an authorized deployment');
const base=new URL(process.env.VISIT_BAA_QA_URL);
const browser=await chromium.launch(browserLaunchOptions('chrome'));
try{
 for(const name of ['register.html','traveler-register.html','login.html','forgot-password.html']){
  const page=await browser.newPage({viewport:{width:390,height:844}});
  let attemptedWrites=0;
  await page.route('**/*',route=>['GET','HEAD','OPTIONS'].includes(route.request().method())?route.continue():(attemptedWrites++,route.abort()));
  await page.goto(new URL(name,base).href,{waitUntil:'networkidle',timeout:60000});
  const form=page.locator('form').first();
  const email=page.locator('#email');
  assert.equal(await form.evaluate(node=>node.checkValidity()),false,name+' rejects blank required fields');
  await email.fill('not-an-email');
  assert.equal(await email.evaluate(node=>node.validity.typeMismatch),true,name+' rejects invalid email');
  if(name.includes('register')){
    await page.locator('#fullName').fill('Synthetic QA validation');
    await page.locator('#phone').fill('0000000');
    await email.fill('qa-validation@example.invalid');
    await page.locator('#password').fill('Test-only-password-1!');
    await page.locator('#confirmPassword').fill('Test-only-password-2!');
    if(await page.locator('#termsAccepted').count())await page.locator('#termsAccepted').check();
    await form.locator('button[type=submit]').click();
    await page.locator('#formMessage').waitFor({state:'visible'});
    assert.match(await page.locator('#formMessage').textContent(),/password confirmation does not match/i);
  }
  assert.equal(attemptedWrites,0,name+' validation must not submit network writes');
  console.log(name+' native and client validation PASSED (no writes)');
  await page.close();
 }
}finally{await browser.close();}
