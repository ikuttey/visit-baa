import assert from 'node:assert/strict';
import { calculateListingPrice, calculatePriceBreakdown, quantityForPriceUnit, serializePriceSnapshot, effectiveRoomNightlyPrice, calculatePromotionDiscount, summarizeRoomPricing, roomDisplayName, standardRoomStaySubtotal } from '../assets/js/pricing.js';

const included=(id,name,type='custom')=>({id,name,component_type:type,charge_status:'included',amount:null,currency:'USD',price_unit:null,tiers:[]});
const charge=(id,name,amount,priceUnit,status='required',extra={})=>({id,name,component_type:'custom',charge_status:status,amount,currency:'USD',price_unit:priceUnit,tiers:[],...extra});

const dolphin={id:'dolphin',business_id:'operator-a',title:'Dolphin Watching',category:'excursion',pricing_mode:'main_plus_components',price:50,currency:'USD',price_unit:'per_person',price_unit_confirmed:true,price_components:[included('guide','Guide','guide'),included('water','Drinking water','food_drink')]};
const dolphinPrice=calculatePriceBreakdown(dolphin,{adults:4,children:0});
assert.equal(dolphinPrice.requiredTotal,200,'USD 50 per person must total USD 200 for four adults');
assert.equal(dolphinPrice.included.length,2);
assert.ok(dolphinPrice.included.every((line)=>line.amount===0),'included components must never increase the total');

const hanifaru={id:'hanifaru',business_id:'operator-b',title:'Hanifaru Bay Snorkelling',category:'excursion',pricing_mode:'components_only',price:null,currency:'USD',price_unit:'per_person',price_unit_confirmed:true,price_components:[
  charge('transfer','Transfer',100,'per_trip'),charge('guide','Guide',15,'per_person'),charge('adult-ticket','Hanifaru Adult Ticket',30,'per_adult'),
  charge('child-ticket','Hanifaru Child Ticket',15,'per_child'),charge('kit','Snorkelling kit',10,'per_person','optional')
]};
const requiredOnly=calculatePriceBreakdown(hanifaru,{adults:4,children:0});
assert.equal(requiredOnly.requiredTotal,280,'component-only required total must match the Hanifaru example');
assert.equal(requiredOnly.finalTotal,280,'optional equipment must be excluded until selected');
assert.equal(requiredOnly.lines.some((line)=>line.isMain),false,'component-only listings must not invent a main price');
const withKit=calculatePriceBreakdown(hanifaru,{adults:4,children:0},['kit']);
assert.equal(withKit.optionalTotal,40);
assert.equal(withKit.finalTotal,320,'selected optional equipment must be added transparently');
const requestedExtra={...hanifaru,price_components:[...hanifaru.price_components,charge('private','Private upgrade',null,'price_on_request','optional')]};
const withRequestedExtra=calculatePriceBreakdown(requestedExtra,{adults:4},['private']);
assert.equal(withRequestedExtra.requiredTotal,280,'a pending optional extra must not hide the known required total');
assert.equal(withRequestedExtra.finalTotal,null,'a selected price-on-request extra must make the final total pending');

const tiered={...hanifaru,id:'tiered',price_components:[charge('boat','Private boat',200,'per_boat','required',{tiers:[
  {id:'small',minimum_guests:1,maximum_guests:4,amount:180,calculation_kind:'fixed_total'},
  {id:'large',minimum_guests:5,maximum_guests:8,amount:35,calculation_kind:'per_unit'}
]})]};
assert.equal(calculatePriceBreakdown(tiered,{adults:4}).requiredTotal,180,'fixed guest tiers must override the component price once');
assert.equal(calculatePriceBreakdown(tiered,{adults:6}).requiredTotal,35,'a per-unit tier on a per-boat component must use one boat');
assert.equal(quantityForPriceUnit('per_group',{adults:7},4),2,'group charges must use operator-entered group capacity');

for(const [unit,context,expected] of [
  ['per_person',{adults:2,children:1},3],['per_adult',{adults:2,children:1},2],['per_child',{adults:2,children:1},1],
  ['per_booking',{adults:4},1],['per_trip',{adults:4},1],['per_boat',{adults:4},1],['per_vehicle',{adults:4},1],
  ['per_direction',{directions:2},2],['per_hour',{hours:3},3],['per_day',{days:2},2],['per_session',{sessions:2},2],
  ['per_dive',{dives:3},3],['per_item',{items:4},4],['per_set',{sets:2},2],['fixed',{adults:8},1]
]) assert.equal(quantityForPriceUnit(unit,context),expected,`${unit} must have deterministic quantity math`);

const snapshot=serializePriceSnapshot(hanifaru,{adults:4,children:0},['kit']);
assert.equal(snapshot.required_total,requiredOnly.requiredTotal,'operator, public, trip and booking surfaces must serialize the same required total');
assert.equal(snapshot.final_total,withKit.finalTotal);
assert.equal(snapshot.provider_business_id,'operator-b');
assert.equal(snapshot.lines.find((line)=>line.component_id==='kit').selected,true);
assert.equal(calculateListingPrice(hanifaru,{adults:4,children:0}).total,280,'the compatibility API must use the same component engine');

console.log('Reusable activity/package pricing, optional extras, group tiers, and snapshots passed.');

const room={id:'r',base_price:90,maximum_guests:2};
const standard=[{room_id:'r',available_date:'2027-01-10',price_override:100}];
const fixedRate={id:'plan',room_id:'r',nightly_price:130,pricing_mode:'fixed'};
const calendar=[{room_id:'r',rate_plan_id:'plan',available_date:'2027-01-10',price_override:150}];
assert.equal(effectiveRoomNightlyPrice(room,null,{date:'2027-01-10',roomInventory:standard,rateCalendar:calendar}),100);
assert.equal(effectiveRoomNightlyPrice(room,fixedRate,{date:'2027-01-10',roomInventory:standard,rateCalendar:calendar}),150);
assert.equal(effectiveRoomNightlyPrice(room,fixedRate,{date:'2027-01-11',roomInventory:standard,rateCalendar:calendar}),130);
assert.equal(effectiveRoomNightlyPrice(room,fixedRate,{date:'2027-01-10',roomInventory:standard}),130,'standard override must not replace independent named rates');
assert.equal(effectiveRoomNightlyPrice(room,{id:'derived',room_id:'r',pricing_mode:'derived_percent',parent_rate_plan_id:'plan',adjustment_value:10},{ratePlans:[fixedRate]}),143);
assert.equal(effectiveRoomNightlyPrice(room,{...fixedRate,occupancy_pricing:{'2':115}},{partySize:2}),115);
assert.equal(effectiveRoomNightlyPrice(room,null,{date:'2027-01-10',roomInventory:[{...standard[0],price_override:0}]}),0,'zero override is valid');
console.log('Daily room and named rate-plan pricing parity passed.');


const earlyBird={id:'early',name:'Early booking',discount_type:'percent',discount_value:10,valid_from:'2027-01-01',valid_until:'2027-12-31',booking_from:'2026-12-01',booking_until:'2027-02-01',minimum_nights:2,minimum_lead_days:30,applies_to_rate_plan_id:'flex',stacking_mode:'best_only'};
const promotionQuote=(offers,context={})=>calculatePromotionDiscount(offers,144,{bookingDate:'2026-12-31',stayDate:'2027-01-30',nights:2,ratePlanId:'flex',...context}).discount;
assert.equal(promotionQuote([earlyBird]),14.4,'exactly 30 days and eligible rate');
assert.equal(promotionQuote([earlyBird],{stayDate:'2027-01-29'}),0,'29 days is not eligible');
assert.equal(promotionQuote([earlyBird],{ratePlanId:'nonrefundable'}),0,'wrong rate');
assert.equal(promotionQuote([earlyBird],{ratePlanId:null}),0,'unrestricted room rate is not a named eligible plan');
assert.equal(promotionQuote([earlyBird],{nights:1}),0,'minimum stay');
assert.equal(promotionQuote([earlyBird],{stayDate:'2028-01-01'}),0,'expired stay window');
assert.equal(promotionQuote([earlyBird],{bookingDate:'2027-02-02',stayDate:'2027-03-04'}),0,'expired booking window');
assert.equal(promotionQuote([earlyBird],{bookingDate:'2026-11-30'}),0,'booking not started');
assert.equal(promotionQuote([earlyBird],{stayDate:null}),0,'no stay date yet');
assert.equal(promotionQuote([{...earlyBird,minimum_lead_days:null,maximum_lead_days:7}],{stayDate:'2027-01-08'}),0,'last minute cutoff');
assert.equal(promotionQuote([{...earlyBird,days_of_week:[7]}]),0,'only selected weekdays');
assert.equal(promotionQuote([{...earlyBird,days_of_week:[6]}]),14.4,'eligible ISO weekday');
assert.equal(promotionQuote([earlyBird,{...earlyBird,id:'s1',discount_type:'fixed',discount_value:10,stacking_mode:'stackable'},{...earlyBird,id:'s2',discount_type:'fixed',discount_value:8,stacking_mode:'stackable'}]),18,'use stackable total instead of best individual discount');
assert.equal(promotionQuote([earlyBird,{...earlyBird,id:'s3',discount_type:'fixed',discount_value:150,stacking_mode:'stackable'}]),144,'discount capped at subtotal');
console.log('Promotion eligibility and stacking parity passed.');

const roomListing={category:'accommodation',currency:'USD',price_unit:'per_room_per_night',pricing_mode:'main_plus_components'};
const garden={id:'garden',name:'Standard Double',view_type:'Garden view',currency:'USD',base_price:65,maximum_guests:2,quantity:4,is_active:true};
const beach={id:'beach',name:'Family',view_type:'Beachfront',currency:'USD',base_price:125,maximum_guests:4,quantity:2,is_active:true};
assert.deepEqual(summarizeRoomPricing(roomListing,[garden,beach]),{price:65,price_per_night:65,maximum_guests:4,number_of_rooms:6,room_type:'Multiple room types'});
assert.equal(summarizeRoomPricing(roomListing,[{...garden,is_active:false},beach]).price,125);
assert.equal(summarizeRoomPricing({...roomListing,price_unit:'per_property_per_night'},[garden,beach]),null);
assert.equal(summarizeRoomPricing({...roomListing,pricing_mode:'components_only'},[garden,beach]),null);
assert.equal(summarizeRoomPricing(roomListing,[garden,{...beach,currency:'MVR'}]),null);
assert.equal(summarizeRoomPricing(roomListing,[]),null);
assert.equal(roomDisplayName(beach),'Family · Beachfront');
assert.equal(roomDisplayName(garden),'Standard Double · Garden view');
const dates=['2027-01-01','2027-01-02'];
const overrides=[{room_id:'beach',available_date:dates[0],price_override:150},{room_id:'garden',available_date:dates[0],price_override:80}];
assert.equal(standardRoomStaySubtotal(beach,dates,2,overrides),550);
assert.equal(standardRoomStaySubtotal(garden,dates,2,overrides),290);
assert.equal(standardRoomStaySubtotal(garden,dates,1,[{room_id:'garden',available_date:dates[0],price_override:0}]),65);
console.log('Distinct room views, room-level prices, starting-price summary and dated room totals passed.');
