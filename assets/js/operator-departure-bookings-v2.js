// Booking groups for a single transport departure. All inventory mutations use checked RPCs.
import {localDateString} from './operator-shell.js';

const sourceNames={direct:'Direct',walk_in:'Walk-in',agent:'Travel agent',other:'Other',visit_baa:'Visit Baa'};
function make(tag,text='',className=''){const node=document.createElement(tag);if(text)node.textContent=text;if(className)node.className=className;return node;}
function button(text,cls='button secondary'){const b=make('button',text,cls);b.type='button';return b;}
function field(label,input){const l=make('label',label,'field');input.setAttribute('aria-label',label);l.append(input);return l;}
function input(type='text',maxLength=160){const i=document.createElement('input');i.type=type;if(type==='text')i.maxLength=maxLength;return i;}
export async function openDepartureBookings({client,session,business,onChange}){
 if(document.querySelector('dialog[open]'))return;
 const dialog=make('dialog');dialog.className='dialog departure-bookings-dialog';dialog.setAttribute('aria-labelledby','departureBookingsTitle');
 const host=make('section','','dialog-body departure-bookings-body');dialog.append(host);
 const title=make('h2','Departure bookings');title.id='departureBookingsTitle';host.append(title,make('p',session.available_date+' · '+(session.start_time?.slice(0,5)||'Flexible time')+' · '+business.business_name));
 const summary=make('p','','attention-strip'),message=make('p','','help'),groups=make('div');message.setAttribute('role','status');host.append(summary,message,groups);
 const form=make('form','','form-grid');host.append(form);
 form.append(make('h3','Add external booking'));
 const name=input();name.required=true;name.autocomplete='off';
 const quantity=input('number');quantity.min='1';quantity.step='1';quantity.required=true;quantity.value='1';
 const source=make('select');for(const key of ['direct','walk_in','agent','other'])source.append(new Option(sourceNames[key],key));
 const reference=input();reference.autocomplete='off';
 form.append(field('Lead passenger',name),field('Seats',quantity),field('Source',source),field('Reference (optional)',reference));
 const save=make('button','Reserve seats','button aqua');save.type='submit';form.append(save);
 const hint=make('p','Includes confirmed booking groups, not individual passenger identity records. External reservations are not automatically paid through Visit Baa.','help');host.append(hint);
 const close=button('Done');host.append(close);close.onclick=()=>dialog.close();dialog.addEventListener('close',()=>dialog.remove());
 let requestId=crypto.randomUUID(),busy=false,current=session;
 function setMessage(text,error=false){message.textContent=text;message.setAttribute('role',error?'alert':'status');}
 function setBusy(value){busy=value;close.disabled=value;for(const b of groups.querySelectorAll('button'))b.disabled=value;save.disabled=value||form.hidden;}
 async function reload(){
   const [slot,external,main]=await Promise.all([
     client.from('availability').select('*').eq('id',session.id).maybeSingle(),
     client.from('external_transport_bookings').select('id,source,guest_name,reference,seats,status').eq('business_id',business.id).eq('availability_id',session.id).order('created_at'),
     client.from('booking_enquiries').select('id,booking_reference,guest_full_name,guest_count,status').eq('business_id',business.id).eq('availability_id',session.id).in('status',['confirmed','completed','no_show']).order('created_at')
   ]);
   for(const r of [slot,external,main])if(r.error)throw r.error;
   if(!slot.data)throw new Error('Departure is no longer accessible.');
   current=slot.data;const remaining=Number(current.remaining_spaces||0);
   summary.textContent=remaining+' available · '+Number(current.booked_spaces||0)+' Visit Baa · '+Number(current.external_booked_spaces||0)+' external · '+Number(current.held_spaces||0)+' held';
   form.hidden=!!current.is_blocked||!!current.stop_sell||current.available_date<localDateString()||remaining<1;
   quantity.max=String(remaining);save.disabled=busy||form.hidden;if(form.hidden)form.reset();
   groups.replaceChildren(make('h3','Booking group manifest'));
   const rows=[...(main.data||[]).map(r=>({...r,source:'visit_baa',guest_name:r.guest_full_name,reference:r.booking_reference,seats:r.guest_count})),...(external.data||[])];
   if(!rows.length){groups.append(make('p','No confirmed or external bookings for this departure.','help'));return;}
   const wrap=make('div','','table-wrap'),table=make('table'),head=make('thead'),tr=make('tr');
   for(const label of ['Lead passenger','Seats','Source / reference','Status','Action'])tr.append(make('th',label));head.append(tr);table.append(head);
   const body=make('tbody');
   for(const r of rows){
     const row=make('tr');for(const val of [r.guest_name||'—',String(r.seats),sourceNames[r.source]+(r.reference?' · '+r.reference:''),String(r.status).replaceAll('_',' ')])row.append(make('td',val));
     const action=make('td');
     if(r.source!=='visit_baa'&&r.status==='active'){const cancel=button('Cancel booking','button small secondary');cancel.disabled=busy;cancel.onclick=async()=>{if(busy||!confirm('Cancel this external booking and release its seats?'))return;setBusy(true);try{const {error}=await client.rpc('operator_cancel_external_transport_booking',{p_booking_id:r.id});if(error)throw error;await reload();await onChange();setMessage('External booking cancelled. Seats restored.');}catch(e){setMessage(e.message,true);}finally{setBusy(false);}};action.append(cancel);}
     else if(r.source==='visit_baa'){const link=make('a','View booking');link.href='operator-reservations.html?id='+encodeURIComponent(r.id);action.append(link);}
     else action.textContent='—';row.append(action);body.append(row);
   }
   table.append(body);wrap.append(table);groups.append(wrap);
 }
 form.onsubmit=async e=>{
   e.preventDefault();if(busy||form.hidden)return;if(!name.value.trim())return setMessage('Enter the lead passenger name.',true);
   const seats=Number(quantity.value);if(!Number.isInteger(seats)||seats<1||seats>Number(current.remaining_spaces))return setMessage('Choose a valid number of available seats.',true);
   setBusy(true);try{
     const {error}=await client.rpc('operator_create_external_transport_booking',{p_departure_id:session.id,p_request_id:requestId,p_source:source.value,p_guest_name:name.value.trim(),p_seats:seats,p_reference:reference.value.trim()||null});
     if(error)throw error;requestId=crypto.randomUUID();form.reset();await reload();await onChange();setMessage('External booking saved. Available seat inventory updated.');
   }catch(e){setMessage(e.message,true);}finally{setBusy(false);}
 };
 // A retry of an unchanged submission uses the same idempotency key.
 form.addEventListener('input',()=>{if(!busy)requestId=crypto.randomUUID();});
 dialog.addEventListener('cancel',e=>{if(busy)e.preventDefault();});
 document.body.append(dialog);dialog.showModal();setBusy(true);
 try{await reload();}catch(e){form.hidden=true;setMessage(e.message,true);}finally{setBusy(false);}
}
