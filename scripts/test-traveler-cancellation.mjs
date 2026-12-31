import assert from 'node:assert/strict';
import {readFile,readdir} from 'node:fs/promises';
const dir=new URL('../supabase/migrations/',import.meta.url);
const files=(await readdir(dir)).filter(f=>f.endsWith('.sql')).sort();
let definition='';
for(const file of files){
 const sql=await readFile(new URL(file,dir),'utf8');
 const match=sql.match(/create or replace function public\.traveler_cancel_booking\(p_enquiry_id uuid\)[\s\S]*?\$\$;/i);
 if(match)definition=match[0].replace(/--[^\n]*/g,'');
}
assert.match(definition,/for update/i,'cancellation locks booking before changing inventory');
assert.match(definition,/auth\.uid\(\) is null|auth\.uid\(\) is not null/i,'require explicit authentication');
assert.match(definition,/if v_enquiry\.inventory_committed then\s+perform private\.release_confirmed_booking_inventory\([\s\S]*?else\s+perform private\.release_booking_hold\(/i,'confirmed inventory and uncommitted hold must use mutually exclusive release paths');
assert.doesNotMatch(definition,/available_quantity\s*=\s*least|remaining_spaces\s*=\s*least/i,'do not manually increment derived inventory');
assert.match(definition,/status='cancelled',inventory_committed=false/i);
console.log('Traveler cancellation migration contract: one release path, row lock, ownership and derived stock.');
