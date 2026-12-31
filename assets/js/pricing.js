import { maldivesToday } from './maldives-date.js';
export const PRICE_UNIT_LABELS=Object.freeze({
  per_room_per_night:'Per room per night',per_property_per_night:'Per property per night',per_person_per_night:'Per person per night',fixed_stay:'Fixed stay total',
  per_person:'Per person',per_adult:'Per adult',per_child:'Per child',per_infant:'Per infant',per_group:'Per group',per_booking:'Per booking',
  per_trip:'Per trip',per_package:'Per package',per_boat:'Per boat',per_vehicle:'Per vehicle',per_direction:'Per direction',per_leg:'Per direction',
  per_hour:'Per hour',per_day:'Per day',per_night:'Per night',per_session:'Per session',per_dive:'Per dive',per_item:'Per item',per_set:'Per set',
  per_room:'Per room',fixed:'Fixed total',price_on_request:'Price on request',per_transfer:'Per transfer'
});

export const ALL_PRICE_UNITS=Object.freeze([
  'per_person','per_adult','per_child','per_infant','per_group','per_booking','per_trip','per_package','per_boat','per_vehicle',
  'per_direction','per_transfer','per_leg','per_hour','per_day','per_night','per_session','per_dive','per_item','per_set','per_room','fixed','price_on_request'
]);

export const CATEGORY_PRICE_UNITS=Object.freeze({
  accommodation:['per_room_per_night','per_property_per_night','per_person_per_night','fixed_stay','per_room','per_night','per_day','price_on_request'],
  transfer:['per_person','per_adult','per_child','per_infant','per_booking','per_trip','per_boat','per_vehicle','per_direction','per_leg','per_transfer','fixed','price_on_request'],
  activity:ALL_PRICE_UNITS.filter(unit=>unit!=='per_transfer')
});

export const COMPONENT_PRESETS=Object.freeze([
  {type:'guide',name:'Guide'},{type:'transfer',name:'Transfer / Boat'},{type:'pickup',name:'Pickup'},{type:'ticket',name:'Entrance / Ticket'},
  {type:'snorkelling_equipment',name:'Snorkelling Equipment'},{type:'diving_equipment',name:'Diving Equipment'},
  {type:'fishing_equipment',name:'Fishing Equipment'},{type:'food_drink',name:'Food / Drink'},
  {type:'private_upgrade',name:'Private Upgrade'},{type:'custom',name:'Custom Charge'}
]);

export function priceUnitLabel(unit){return PRICE_UNIT_LABELS[unit]||String(unit||'Price unit').replaceAll('_',' ');}
export function priceUnitsForCategory(category){return CATEGORY_PRICE_UNITS[category==='accommodation'?'accommodation':category==='transfer'?'transfer':'activity'];}
const amount=(value)=>{const number=Number(value);return value!==null&&value!==''&&Number.isFinite(number)?number:null;};
const positive=(value,fallback=1)=>{const number=Number(value);return Number.isFinite(number)&&number>=0?number:fallback;};
const numberText=(value)=>new Intl.NumberFormat('en',{maximumFractionDigits:2}).format(value);

export function normalizePriceContext(context={}){
  const adults=positive(context.adults,1);const children=positive(context.children,0);const infants=positive(context.infants,0);
  return{adults,children,infants,people:adults+children+infants,rooms:positive(context.rooms,1),nights:positive(context.nights,1),
    bookings:positive(context.bookings,1),trips:positive(context.trips,1),packages:positive(context.packages,1),boats:positive(context.boats,1),
    vehicles:positive(context.vehicles,1),directions:positive(context.directions,1),hours:positive(context.hours,1),days:positive(context.days,1),
    sessions:positive(context.sessions,1),dives:positive(context.dives,1),items:positive(context.items,1),sets:positive(context.sets,1)};
}

export function quantityForPriceUnit(unit,context={},groupCapacity=null){
  const c=normalizePriceContext(context);
  return({per_person:c.people,per_adult:c.adults,per_child:c.children,per_infant:c.infants,
    per_group:groupCapacity?Math.ceil(c.people/Number(groupCapacity)):1,per_booking:c.bookings,per_trip:c.trips,per_package:c.packages,
    per_boat:c.boats,per_vehicle:c.vehicles,per_direction:c.directions,per_leg:c.directions,per_transfer:c.directions,
    per_hour:c.hours,per_day:c.days,per_night:c.nights,per_session:c.sessions,per_dive:c.dives,per_item:c.items,per_set:c.sets,
    per_room:c.rooms,per_room_per_night:c.rooms*c.nights,per_property_per_night:c.nights,per_person_per_night:c.people*c.nights,
    fixed_stay:1,fixed:1,price_on_request:0}[unit]??1);
}

function tierFor(component,people){return(component.tiers||[]).find((tier)=>people>=Number(tier.minimum_guests)&&people<=Number(tier.maximum_guests))||null;}

export function calculatePriceComponent(component,context={},selectedOptionalIds=[]){
  const c=normalizePriceContext(context);const status=component.charge_status||component.status||'required';
  const selected=status!=='optional'||selectedOptionalIds.includes(component.id);const unit=component.price_unit||component.unit||null;
  if(status==='included')return{...component,status,unit,quantity:0,rate:null,amount:0,selected:true,pending:false,tier:null};
  const tier=tierFor(component,c.people);const rate=amount(tier?.amount??component.amount??component.operator_price);
  const quantity=quantityForPriceUnit(unit,c,component.group_capacity);
  const pending=unit==='price_on_request'||rate===null;
  const calculated=pending?null:tier?.calculation_kind==='fixed_total'?rate:rate*quantity;
  return{...component,status,unit,quantity,rate,amount:calculated,selected,pending,tier};
}

export function listingPriceComponents(listing){
  const configured=Array.isArray(listing.price_components)?listing.price_components:Array.isArray(listing.listing_price_components)?listing.listing_price_components:[];
  const components=[];
  if((listing.pricing_mode||'main_plus_components')!=='components_only')components.push({id:'main',component_type:'main',name:'Main service charge',charge_status:'required',amount:listing.price,currency:listing.currency,price_unit:listing.price_unit,group_capacity:listing.group_capacity,isMain:true});
  return[...components,...configured];
}

export function calculatePriceBreakdown(listing,context={},selectedOptionalIds=[]){
  const c=normalizePriceContext(context);const lines=listingPriceComponents(listing).map((component)=>{
    if(component.isMain&&listing.category==='accommodation'&&component.price_unit==='per_person_per_night'&&amount(listing.child_price)!==null){
      const total=(amount(listing.price)*c.adults+amount(listing.child_price)*c.children+amount(listing.price)*c.infants)*c.nights;
      return{...calculatePriceComponent(component,c,selectedOptionalIds),quantity:c.people*c.nights,amount:total,rate:amount(listing.price),pending:false};
    }
    if(component.isMain&&['per_person','per_adult'].includes(component.price_unit)&&amount(listing.child_price)!==null){
      const infantRate=component.price_unit==='per_person'?amount(listing.price):0;const total=amount(listing.price)*c.adults+amount(listing.child_price)*c.children+infantRate*c.infants;
      return{...calculatePriceComponent(component,c,selectedOptionalIds),quantity:c.people,amount:total,rate:amount(listing.price),pending:false};
    }
    return calculatePriceComponent(component,c,selectedOptionalIds);
  });
  const required=lines.filter((line)=>line.status==='required');const included=lines.filter((line)=>line.status==='included');
  const optional=lines.filter((line)=>line.status==='optional');const selectedOptional=optional.filter((line)=>line.selected);
  const requiredPending=required.some((line)=>line.pending);const optionalPending=selectedOptional.some((line)=>line.pending);const requiredTotal=requiredPending?null:required.reduce((sum,line)=>sum+Number(line.amount||0),0);
  const optionalTotal=optionalPending?null:selectedOptional.reduce((sum,line)=>sum+Number(line.amount||0),0);const finalTotal=requiredTotal===null||optionalTotal===null?null:requiredTotal+optionalTotal;
  return{currency:listing.currency||lines[0]?.currency||'USD',context:c,lines,required,included,optional,selectedOptional,requiredTotal,optionalTotal,finalTotal,pending:requiredPending||optionalPending,requiredPending,optionalPending};
}

export function componentMath(line){
  if(line.status==='included')return'Included';if(line.pending)return'Price on request';
  if(line.tier?.calculation_kind==='fixed_total')return`${numberText(line.rate)} fixed total for ${line.tier.minimum_guests}–${line.tier.maximum_guests} guests`;
  return line.quantity===1?`${numberText(line.rate)} ${priceUnitLabel(line.unit).toLowerCase()}`:`${numberText(line.rate)} × ${numberText(line.quantity)}`;
}

export function calculateListingPrice(listing,context={}){
  if(listing.price_unit_confirmed===false&&(listing.pricing_mode||'main_plus_components')!=='components_only')return{total:null,math:'Price confirmation required',unitLabel:priceUnitLabel(listing.price_unit),pending:true,breakdown:null};
  const breakdown=calculatePriceBreakdown(listing,context,context.selectedOptionalIds||[]);
  const priced=breakdown.required.filter((line)=>!line.pending);const math=breakdown.pending?'Price confirmation required':priced.length===1?componentMath(priced[0]):`${priced.length} required charge${priced.length===1?'':'s'} included`;
  return{total:breakdown.requiredTotal,finalTotal:breakdown.finalTotal,math,unitLabel:priceUnitLabel(listing.price_unit),pending:breakdown.pending,breakdown};
}

export function serializePriceSnapshot(listing,context={},selectedOptionalIds=[]){
  const result=calculatePriceBreakdown(listing,context,selectedOptionalIds);
  return{version:1,listing_id:listing.id,provider_business_id:listing.business_id,currency:result.currency,party:result.context,
    lines:result.lines.map((line)=>({component_id:line.id==='main'?null:line.id,name:line.name,component_type:line.component_type,status:line.status,
      operator_price:line.rate,currency:line.currency||result.currency,unit:line.unit,quantity:line.quantity,calculated_amount:line.amount,selected:line.selected,
      tier_id:line.tier?.id||null,tier_calculation:line.tier?.calculation_kind||null})),required_total:result.requiredTotal,
    selected_optional_total:result.optionalTotal,final_total:result.finalTotal,price_pending:result.pending};
}

// Mirrors private.effective_room_rate: standard room daily overrides are not
// automatically applied to independently priced named rate plans.
export function effectiveRoomNightlyPrice(room,rate=null,{date=null,partySize=null,roomInventory=[],rateCalendar=[],ratePlans=[]}={}){
  const roomId=room.id,rateId=rate?.id||null;
  const valid=value=>value!==null&&value!==undefined&&value!==''&&Number.isFinite(Number(value));
  let price=Number(room.base_price||0);
  if(rateId){
    if((rate.pricing_mode||'fixed')==='fixed')price=valid(rate.nightly_price)?Number(rate.nightly_price):price;
    else{
      const parent=ratePlans.find(p=>p.id===rate.parent_rate_plan_id&&p.room_id===roomId);
      const base=valid(parent?.nightly_price)?Number(parent.nightly_price):price;
      const adjustment=Number(rate.adjustment_value||0);
      price=rate.pricing_mode==='derived_percent'?Math.round((base*(1+adjustment/100)+Number.EPSILON)*100)/100:rate.pricing_mode==='derived_amount'?base+adjustment:base;
      price=Math.max(0,price);
    }
    if(partySize!=null){
      const key=String(Math.min(Number(room.maximum_guests)||1,Math.max(1,Number(partySize))));
      const occupancy=rate.occupancy_pricing?.[key];
      if(valid(occupancy)&&Number(occupancy)>=0)price=Number(occupancy);
    }
  }
  if(date){
    const explicit=rateCalendar.find(row=>row.room_id===roomId&&(row.rate_plan_id||null)===rateId&&row.available_date===date)?.price_override;
    const legacy=rateCalendar.find(row=>row.room_id===roomId&&!row.rate_plan_id&&row.available_date===date)?.price_override;
    if(valid(explicit))price=Number(explicit);else if(valid(legacy))price=Number(legacy);
    if(!rateId){
      const standard=roomInventory.find(row=>row.room_id===roomId&&row.available_date===date)?.price_override;
      if(valid(standard))price=Number(standard);
    }
  }
  return Math.max(0,price);
}



/** Match private.calculate_promotion_discount: only eligible offers, and the
 * better of the best single offer or the sum of stackable offers. */
export function calculatePromotionDiscount(promotions,subtotal,{stayDate,ratePlanId=null,nights=1,bookingDate=maldivesToday()}={}){
  const noDiscount={discount:0,offers:[]};
  const amount=Number(subtotal);
  const dateValue=value=>{if(!/^\d{4}-\d{2}-\d{2}$/.test(value||''))return NaN;const date=new Date(value+'T00:00:00Z');return Number.isFinite(date.getTime())&&date.toISOString().slice(0,10)===value?date.getTime():NaN;};
  const stayTime=dateValue(stayDate),bookingTime=dateValue(bookingDate);
  if(!Number.isFinite(amount)||amount<=0||!Number.isFinite(stayTime)||!Number.isFinite(bookingTime)||Number(nights)<1)return noDiscount;
  const lead=Math.max(0,(stayTime-bookingTime)/86400000);
  const day=new Date(stayTime).getUTCDay()||7;
  let best=0,bestOffer=null,stack=0;const stackOffers=[];
  for(const offer of promotions||[]){
    if(offer.is_active===false||!offer.valid_from||!offer.valid_until||stayDate<offer.valid_from||stayDate>offer.valid_until)continue;
    if(offer.booking_from&&bookingDate<offer.booking_from||offer.booking_until&&bookingDate>offer.booking_until)continue;
    if(offer.minimum_nights!=null&&Number(nights)<Number(offer.minimum_nights)||offer.minimum_lead_days!=null&&lead<Number(offer.minimum_lead_days)||offer.maximum_lead_days!=null&&lead>Number(offer.maximum_lead_days))continue;
    if(offer.applies_to_rate_plan_id!=null&&offer.applies_to_rate_plan_id!==ratePlanId)continue;
    if(offer.days_of_week!=null&&(!Array.isArray(offer.days_of_week)||!offer.days_of_week.map(Number).includes(day)))continue;
    const value=Number(offer.discount_value);if(!Number.isFinite(value)||value<=0)continue;
    const raw=offer.discount_type==='percent'?Math.round((amount*value/100+Number.EPSILON)*100)/100:value;
    const discount=Math.min(amount,Math.max(0,raw));
    if(offer.stacking_mode==='stackable'){stack+=discount;stackOffers.push(offer);}
    else if(discount>best){best=discount;bestOffer=offer;}
  }
  const useStack=stack>best;
  return{discount:Math.min(amount,Math.round((Math.max(best,stack)+Number.EPSILON)*100)/100),offers:useStack?stackOffers:bestOffer?[bestOffer]:[]};
}


/** Derived discovery fields only; inventory and room prices stay room-specific.
 * Never overwrite whole-property, components-only or mixed-currency pricing. */
export function summarizeRoomPricing(listing,rooms=[]){
  if(listing.category!=='accommodation'||listing.price_unit!=='per_room_per_night'||(listing.pricing_mode||'main_plus_components')!=='main_plus_components')return null;
  const active=rooms.filter(room=>room.is_active!==false);
  if(!active.length||active.some(room=>room.currency!==listing.currency||room.base_price==null||!Number.isFinite(Number(room.base_price))||Number(room.base_price)<0))return null;
  const price=Math.min(...active.map(room=>Number(room.base_price)));
  return {price,price_per_night:price,maximum_guests:Math.max(...active.map(room=>Number(room.maximum_guests)||1)),number_of_rooms:active.reduce((sum,room)=>sum+Number(room.quantity||0),0),room_type:active.length===1?active[0].name:'Multiple room types'};
}
export function roomDisplayName(room){
  return [room?.name||'Room',room?.view_type].filter(Boolean).join(' · ');
}
/** Standard room estimate for the exact dates, not the listing's generic price. */
export function standardRoomStaySubtotal(room,dates,roomsRequested,inventory=[]){
  return dates.reduce((sum,date)=>sum+effectiveRoomNightlyPrice(room,null,{date,roomInventory:inventory}),0)*roomsRequested;
}
