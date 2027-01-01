import assert from 'node:assert/strict';
import {readFile,readdir} from 'node:fs/promises';
const root=new URL('../',import.meta.url);
const read=path=>readFile(new URL(path,root),'utf8');
// Regression fails against the old UTC and browser-local implementations.
for(const file of ['home.js','homepage-planner.js','public-listings.js','listing-detail.js','manta-planner.js','traveler-dashboard.js','pricing.js','operator-availability.js','operator-external-booking-edit-v2.js','operator-shell.js']){
 const src=await read('assets/js/'+file);
 assert.doesNotMatch(src,/new Date\(\)\.toISOString\(\)\.slice\(0,\s*10\)|getTimezoneOffset\(\)/,file+' must not use UTC/browser-local today');
 assert.match(src,/maldivesToday/,file+' must use the shared helper');
}
const {maldivesToday,addCalendarDays}=await import('../assets/js/maldives-date.js');
for(const [instant,expected] of [
 ['2026-12-31T19:30:00Z','2027-01-01'], // 00:30 Maldives
 ['2026-12-31T23:59:00Z','2027-01-01'], // 04:59 Maldives
 ['2027-01-01T00:00:00Z','2027-01-01'], // 05:00 Maldives
 ['2026-12-31T18:59:59Z','2026-12-31'],
 ['2026-12-31T19:00:00Z','2027-01-01']
])assert.equal(maldivesToday(new Date(instant)),expected,instant);
assert.equal(addCalendarDays('2026-12-31',1),'2027-01-01');
assert.equal(addCalendarDays('2027-03-14',1),'2027-03-15','civil date arithmetic does not depend on DST');
const migrationFiles=(await readdir(new URL('supabase/migrations/',root))).filter(x=>x.includes('maldives_business_dates'));
assert.equal(migrationFiles.length,1);
const migration=await read('supabase/migrations/'+migrationFiles[0]);
assert.match(migration,/at time zone 'Indian\/Maldives'/i);
for(const name of ['create_booking_request','fill_enquiry_ownership','set_payment_reference_ownership','calculate_promotion_discount','operator_set_room_calendar_range','operator_generate_listing_schedule','operator_create_external_transport_booking','create_external_accommodation_booking','operator_update_external_accommodation_booking']){
 assert.match(migration,new RegExp('function (?:public|private)\\.'+name+'\\(','i'),name+' needs Maldives calendar date');
}
assert.doesNotMatch(migration.replace(/--[^\n]*/g,''),/\bcurrent_date\b/i,'new server definitions must not use UTC current_date');
console.log('Maldives 00:30, 04:59, 05:00, midnight and date arithmetic regression passed.');
const notice = await read('supabase/migrations/20270101000500_maldives_advance_notice.sql');
assert.equal([...notice.matchAll(/\(p_requested_date::timestamp at time zone 'Indian\/Maldives'\)\s*-\s*now\(\)/gi)].length,3,'all three booking notice checks use Maldives midnight');
assert.doesNotMatch(notice,/p_requested_date::timestamp\s*-\s*now\(\)/);
console.log('All three advance-notice definitions use Maldives midnight.');
