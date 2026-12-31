import { requirePublicSupabase } from './supabase-client.js';
import { findRoutes, normalizePlace } from './route-planner.js';
import { datesInStay, nightsBetween } from './marketplace.js';
import { mergeTransportLocations } from './transport-locations.js';
import { DEFAULT_ACTIVITY_TYPES, listingMatchesActivityType, normalizeActivityTypes } from './planner-catalogs.js';
import { calculateListingPrice, effectiveRoomNightlyPrice, calculatePromotionDiscount } from './pricing.js';
import { preferenceMatch, roomComfortClass, stayLocationClass } from './manta-preferences.js';

export const ACTIVITY_LABELS=Object.freeze(Object.fromEntries(DEFAULT_ACTIVITY_TYPES.map((item)=>[item.slug,item.name])));
const OPTIONAL_MODEL_CODES=new Set(['PGRST205','PGRST204','42P01','42703']);
async function optionalQuery(promise){const result=await promise;if(result.error&&OPTIONAL_MODEL_CODES.has(result.error.code))return[];if(result.error)throw result.error;return result.data||[];}
async function loadPublishedListings(client){let result=await client.from('public_listings').select('id,business_id,business_name,title,island,category,listing_kind,is_package,summary,description,property_type,room_type,amenities,included_items,price,currency,price_unit,price_unit_confirmed,pricing_mode,price_components,group_capacity,activity_type_slugs,start_time,end_time,available_spaces,meeting_point,cover_image_path,is_verified,child_price,taxes_amount,fees_amount,duration_minutes,operating_days,package_minimum_guests,package_maximum_guests,pickup_mode,pickup_notes,dropoff_mode,dropoff_notes,package_transfer_options,provider_service_category_slugs').limit(500);if(result.error?.code==='42703')result=await client.from('public_listings').select('id,business_id,business_name,title,island,category,summary,price,currency,price_unit,start_time,end_time,available_spaces,meeting_point,cover_image_path').limit(500);if(result.error)throw result.error;return(result.data||[]).map((listing)=>({is_verified:true,child_price:null,taxes_amount:0,fees_amount:0,description:'',amenities:[],included_items:[],group_capacity:null,activity_type_slugs:[],listing_kind:'standard',is_package:false,pricing_mode:'main_plus_components',price_components:[],package_transfer_options:[],provider_service_category_slugs:[],price_unit_confirmed:listing.category==='accommodation'?!['per_room','per_night'].includes(listing.price_unit):true,...listing}));}
async function loadDestinationCatalog(client){let result=await client.from('public_transport_locations').select('id,slug,name,location_type,island_name,aliases,is_permanent,customer_selectable,sort_order').eq('location_type','island').order('sort_order').order('name');if(result.error?.code==='42703')result=await client.from('public_transport_locations').select('id,slug,name,location_type,island_name,aliases,is_permanent').eq('location_type','island').order('name');if(result.error&&OPTIONAL_MODEL_CODES.has(result.error.code))return[];if(result.error)throw result.error;return result.data||[];}

export async function loadPlannerData(){
  const client=requirePublicSupabase();
  const[destinationRows,publishedListings,rooms,ratePlans,policies,promotions,activityRows,transferRoutes]=await Promise.all([loadDestinationCatalog(client),loadPublishedListings(client),optionalQuery(client.from('public_accommodation_rooms').select('id,listing_id,name,description,maximum_guests,adult_capacity,child_capacity,bed_configuration,room_size_sqm,view_type,quantity,base_price,currency,amenities')),optionalQuery(client.from('public_room_rate_plans').select('id,room_id,name,nightly_price,meal_plan,free_cancellation,is_refundable,sort_order,pricing_mode,parent_rate_plan_id,adjustment_value,occupancy_pricing').order('sort_order')),optionalQuery(client.from('public_listing_policies').select('*')),optionalQuery(client.from('public_promotions').select('*')),optionalQuery(client.from('public_activity_types').select('id,slug,name,description,listing_categories,match_terms,requires_term_match,sort_order').order('sort_order')),optionalQuery(client.from('public_transfer_routes').select('*').order('departure_time'))]);
  const listings=publishedListings;
  listings.forEach((listing)=>{listing.promotions=promotions.filter((promotion)=>promotion.listing_id===listing.id);});
  const destinationLocations=mergeTransportLocations(destinationRows).filter((item)=>item.location_type==='island');
  const islands=[...new Map(destinationLocations.filter((item)=>item.location_type==='island').map((item)=>[normalizePlace(item.name),item.name])).values()];
  return{listings,rooms,ratePlans,transferRoutes,policyMap:new Map(policies.map((policy)=>[policy.listing_id,policy])),locations:destinationLocations,islands,activityTypes:normalizeActivityTypes(activityRows)};
}

// The catalogue describes possible activities, not currently bookable services.
function isActivityListing(listing){return !['accommodation','transfer'].includes(listing.category);}
function operatesOn(listing,date){return !date||!Array.isArray(listing.operating_days)||listing.operating_days.map(Number).includes(new Date(date+'T12:00:00Z').getUTCDay());}
function reachableActivity(data,listing,island,date,input){
  if(!island||normalizePlace(listing.island)===normalizePlace(island))return true;
  if(!date)return false;
  const party={date,adults:input.adults||1,children:input.children||0};
  return Boolean(findRoutes(data.transferRoutes||[],{...party,from:island,to:listing.island}).length&&findRoutes(data.transferRoutes||[],{...party,from:listing.island,to:island}).length);
}
function eligibleActivityListing(data,listing,input={}){
  if(!isActivityListing(listing)||!listing.island)return false;
  const party=Number(input.adults||1)+Number(input.children||0);
  if(listing.listing_kind==='excursion_package'&&((listing.package_minimum_guests&&party<Number(listing.package_minimum_guests))||(listing.package_maximum_guests&&party>Number(listing.package_maximum_guests))))return false;
  const dates=input.startDate&&input.endDate?datesInStay(input.startDate,input.endDate):[null];
  const islands=input.islands?.length?input.islands:[null];
  return islands.some(island=>dates.some(date=>operatesOn(listing,date)&&reachableActivity(data,listing,island,date,input)));
}
export function activityChoices(data,input={}){
  const listings=(data.listings||[]).filter(listing=>eligibleActivityListing(data,listing,input));
  return (data.activityTypes||normalizeActivityTypes()).flatMap(type=>{
    const individual=listings.some(listing=>individualActivityMatch(listing,type));
    const packages=listings.some(listing=>listing.listing_kind==='excursion_package'&&(listing.activity_type_slugs||[]).includes(type.slug));
    return individual||packages?[{value:type.slug,label:type.name,detail:individual?'Published service · availability may require confirmation':'Offered in a published package'}]:[];
  });
}
function activityTypeFor(data,slug){return(data.activityTypes||normalizeActivityTypes()).find((item)=>item.slug===slug)||{slug,name:ACTIVITY_LABELS[slug]||slug,listing_categories:[],match_terms:[],requires_term_match:true};}
export function recommendedActivityIsland(data,input,slug){
  const activityType=activityTypeFor(data,slug);const islands=input.islands||[];const matches=[];
  islands.forEach((island)=>data.listings.filter((listing)=>normalizePlace(listing.island)===normalizePlace(island)&&individualActivityMatch(listing,activityType)).forEach((listing)=>{const calculated=listingPrice(listing,input);matches.push({island,price:calculated.price,currency:listing.currency});}));
  matches.sort(lowestKnownPriceFirst);return matches[0]?.island||islands[0]||'';
}
export async function loadPlannerAvailability(startDate,endDate){if(!startDate||!endDate)return{generic:[],rooms:[],rateCalendar:[]};const client=requirePublicSupabase();const[generic,rooms,rateCalendar]=await Promise.all([optionalQuery(client.from('public_availability').select('id,listing_id,available_date,start_time,end_time,remaining_spaces').gte('available_date',startDate).lte('available_date',endDate)),optionalQuery(client.from('public_room_availability').select('room_id,available_date,available_quantity,price_override').gte('available_date',startDate).lt('available_date',endDate)),optionalQuery(client.from('room_rate_calendar').select('room_id,rate_plan_id,available_date,price_override,stop_sell').gte('available_date',startDate).lte('available_date',endDate))]);return{generic,rooms,rateCalendar};}

function addDays(date,days){const value=new Date(`${date}T12:00:00Z`);value.setUTCDate(value.getUTCDate()+days);return value.toISOString().slice(0,10);}
function quoteTotal(listing,subtotal,{nights=1,stayDate,ratePlanId=null}={}){const {discount}=calculatePromotionDiscount(listing.promotions,subtotal,{nights,stayDate,ratePlanId});return subtotal-discount+Number(listing.taxes_amount||0)+Number(listing.fees_amount||0);}
function listingPrice(listing,input,{nights=1,stayDate=input.startDate,ratePlanId=null}={}){const calculated=calculateListingPrice(listing,{adults:input.adults,children:input.children,rooms:input.rooms,nights});if(calculated.total==null)return{price:null,priceMath:calculated.math,breakdown:calculated.breakdown};const price=quoteTotal(listing,calculated.total,{nights,stayDate,ratePlanId});const adjustments=price!==calculated.total?' · published promotion/taxes/fees applied':'';return{price,priceMath:`${listing.currency} ${calculated.math}${adjustments}`,breakdown:calculated.breakdown};}
function depositPercent(policy){return policy?.payment_condition==='prepayment_required'?100:policy?.payment_condition==='deposit_required'?Number(policy.deposit_percentage??50):0;}
function baseItem(listing,input,extra={}){const policy=input.data.policyMap.get(listing.id);return{listingId:listing.id,businessId:listing.business_id,title:listing.title,businessName:listing.business_name,island:listing.island,category:listing.category,listingKind:listing.listing_kind||'standard',activityTypeSlugs:listing.activity_type_slugs||[],providerServiceSlugs:listing.provider_service_category_slugs||[],imagePath:listing.cover_image_path,verified:Boolean(listing.is_verified),summary:listing.summary||'',description:listing.description||'',amenities:Array.isArray(listing.amenities)?listing.amenities:[],includedItems:Array.isArray(listing.included_items)?listing.included_items:[],currency:extra.currency||listing.currency,priceUnit:listing.price_unit,priceUnitConfirmed:listing.price_unit_confirmed!==false,publishedPrice:listing.price==null?null:Number(listing.price),pricingMode:listing.pricing_mode||'main_plus_components',priceComponents:listing.price_components||[],depositPercentage:depositPercent(policy),meetingPoint:listing.meeting_point,pickupMode:listing.pickup_mode,pickupNotes:listing.pickup_notes,dropoffMode:listing.dropoff_mode,dropoffNotes:listing.dropoff_notes,packageTransferOptions:listing.package_transfer_options||[],endTime:listing.end_time?.slice(0,5)||null,availabilityMode:'live',...extra};}
function lowestKnownPriceFirst(a,b){const aKnown=Number.isFinite(a.price);const bKnown=Number.isFinite(b.price);if(aKnown!==bKnown)return aKnown?-1:1;const aUsd=a.currency==='USD';const bUsd=b.currency==='USD';if(aUsd!==bUsd)return aUsd?-1:1;if(a.currency===b.currency&&aKnown&&a.price!==b.price)return a.price-b.price;if(a.currency!==b.currency)return String(a.currency).localeCompare(String(b.currency));return Number(a.availabilityMode==='request')-Number(b.availabilityMode==='request');}
function capacityMap(rows){return new Map(rows.map((row)=>[`${row.listing_id}:${row.available_date}:${row.start_time||''}`,row]));}
function requestStayCandidate(listing,data,input,checkin,checkout){const nights=nightsBetween(checkin,checkout);const calculated=listingPrice(listing,input,{nights,stayDate:checkin});const item=baseItem(listing,{...input,data},{itemKind:'accommodation',date:checkin,endDate:checkout,rooms:input.rooms,adults:input.adults,children:input.children,price:calculated.price,priceMath:calculated.priceMath,availabilityMode:'request',availability:calculated.price==null?'Availability and price confirmation required':'Estimated price · availability confirmation required',detail:`${nights} nights · request availability`,stayLocationClass:stayLocationClass(listing),roomComfortClass:null,priceNote:calculated.price==null?'The published pricing unit is ambiguous or on request. Final stay total requires operator confirmation.':'The estimate uses the operator’s explicit pricing unit; availability still requires confirmation.'});return Object.assign(item,preferenceMatch(item,input));}

function accommodationCandidates(data,input,availability,island,checkin,checkout){
  const nights=nightsBetween(checkin,checkout);if(!nights)return[];const dates=datesInStay(checkin,checkout);const people=input.adults+input.children;const candidates=[];
  data.listings.filter((listing)=>listing.category==='accommodation'&&normalizePlace(listing.island)===normalizePlace(island)).forEach((listing)=>{
    const before=candidates.length;const allRooms=data.rooms.filter((room)=>room.listing_id===listing.id);const suitable=allRooms.filter((room)=>room.adult_capacity*input.rooms>=input.adults&&room.child_capacity*input.rooms>=input.children&&room.maximum_guests*input.rooms>=people);
    suitable.forEach((room)=>{const rows=availability.rooms.filter((row)=>row.room_id===room.id);if(!dates.every((date)=>rows.some((row)=>row.available_date===date&&Number(row.available_quantity)>=input.rooms)))return;const plans=(data.ratePlans||[]).filter((plan)=>plan.room_id===room.id);const pricedPlans=plans.length?plans:[{id:null,name:null,nightly_price:room.base_price,meal_plan:null}];pricedPlans.forEach((plan)=>{const rateCalendar=availability.rateCalendar||[];if(dates.some(date=>rateCalendar.some(row=>row.room_id===room.id&&(row.rate_plan_id||null)===(plan.id||null)&&row.available_date===date&&row.stop_sell)))return;const nightlyRows=dates.map(date=>effectiveRoomNightlyPrice(room,plan,{date,partySize:Math.ceil(people/input.rooms),roomInventory:rows,rateCalendar,ratePlans:data.ratePlans||[]}));const subtotal=nightlyRows.reduce((sum,price)=>sum+price*input.rooms,0);const sameRate=nightlyRows.every((price)=>price===nightlyRows[0]);const stayClass=stayLocationClass(listing);const roomClass=roomComfortClass(room,listing,plan);const detail=[room.name,plan.name,`${nights} nights`].filter(Boolean).join(' · ');const item=baseItem(listing,{...input,data},{itemKind:'accommodation',date:checkin,endDate:checkout,roomId:room.id,ratePlanId:plan.id,roomName:room.name,ratePlanName:plan.name||null,mealPlan:plan.meal_plan||null,rooms:input.rooms,adults:input.adults,children:input.children,price:quoteTotal(listing,subtotal,{nights,stayDate:checkin,ratePlanId:plan.id||null}),priceMath:sameRate?`${room.currency} ${nightlyRows[0]} × ${input.rooms} room${input.rooms===1?'':'s'} × ${nights} night${nights===1?'':'s'}`:`${room.currency} published nightly rates across ${nights} nights × ${input.rooms} room${input.rooms===1?'':'s'}`,currency:room.currency,availability:'Available for your selected dates.',detail,stayLocationClass:stayClass,roomComfortClass:roomClass,roomAmenities:room.amenities||[],roomView:room.view_type||null,roomSize:room.room_size_sqm||null});candidates.push(Object.assign(item,preferenceMatch(item,input)));});});
    if(candidates.length===before)candidates.push(requestStayCandidate(listing,data,input,checkin,checkout));
  });
  const eligible=candidates.filter((item)=>item.hardMatch!==false);return eligible.sort((a,b)=>(b.preferenceScore||b.score||0)-(a.preferenceScore||a.score||0)||lowestKnownPriceFirst(a,b));
}

function individualActivityMatch(listing,activityType){return listing.listing_kind!=='excursion_package'&&isActivityListing(listing)&&listingMatchesActivityType(listing,activityType);}
function activityCandidates(data,input,availability,island,startDate,endDate,activityType){
  const people=input.adults+input.children;const dates=new Set(datesInStay(startDate,endDate));const slots=capacityMap(availability.generic);const candidates=[];
  data.listings.filter((listing)=>individualActivityMatch(listing,activityType)).forEach((listing)=>{
    const local=normalizePlace(listing.island)===normalizePlace(island);const matches=[...slots.values()].filter((slot)=>slot.listing_id===listing.id&&dates.has(slot.available_date)&&operatesOn(listing,slot.available_date)&&Number(slot.remaining_spaces)>=people);
    const create=(slot)=>{const date=slot?.available_date||[...dates].find(day=>operatesOn(listing,day)&&reachableActivity(data,listing,island,day,input));if(!date)return;const calculated=listingPrice(listing,input,{stayDate:date});let requiredTransferItems=[];let requiredTransferPrice=0;
      if(!local){const outbound=transferCandidates(data,input,island,listing.island,date)[0];const inbound=transferCandidates(data,input,listing.island,island,date)[0];if(!outbound||!inbound)return;requiredTransferItems=[...outbound.items,...inbound.items];requiredTransferPrice=outbound.price+inbound.price;}
      const request=!slot||calculated.price==null;const item=baseItem(listing,{...input,data},{itemKind:'activity',activityTypeSlug:activityType.slug,date,time:slot?.start_time||listing.start_time?.slice(0,5)||null,availabilityId:request?null:slot.id,adults:input.adults,children:input.children,rooms:1,price:calculated.price,serviceRequiredPrice:calculated.price,priceBreakdown:calculated.breakdown,requiredTransferItems,requiredTransferPrice,transportRequired:!local,stayIsland:island,locationPriority:local?0:1,priceMath:calculated.priceMath,availabilityMode:request?'request':'live',availability:request?(calculated.price==null?'Availability and price confirmation required':'Estimated price · availability confirmation required'):`${slot.remaining_spaces} spaces`,detail:`${activityType.name}${slot?.start_time?` · ${slot.start_time.slice(0,5)}`:''}${local?'':` · operates from ${listing.island}`}`,priceNote:!local?`Published outbound and return routes from ${island} are required and included in the complete comparison.`:request?'Published deterministic price shown; final availability requires operator confirmation.':null});candidates.push(item);};
    if(matches.length)matches.forEach(create);else create(null);
  });
  return candidates.sort((a,b)=>lowestKnownPriceFirst(candidateWrapper(a),candidateWrapper(b))||a.locationPriority-b.locationPriority);
}

function plannedActivityDates(data,input,availability,island,startDate,endDate,activityType,days){const stayDates=datesInStay(startDate,endDate);const people=input.adults+input.children;const listingIds=new Set(data.listings.filter((listing)=>normalizePlace(listing.island)===normalizePlace(island)&&individualActivityMatch(listing,activityType)).map((listing)=>listing.id));const liveDates=[...new Set(availability.generic.filter((slot)=>listingIds.has(slot.listing_id)&&stayDates.includes(slot.available_date)&&Number(slot.remaining_spaces)>=people).map((slot)=>slot.available_date))].sort();const chosen=liveDates.slice(0,days);stayDates.forEach((date)=>{if(chosen.length<days&&!chosen.includes(date))chosen.push(date);});return chosen.sort();}

function packageRecommendations(data,input,availability,island,window){
  const selected=new Set(input.activities||[]);if(!selected.size)return[];const people=input.adults+input.children;const dates=datesInStay(window.arrivalDate,window.checkout);const slots=capacityMap(availability.generic);
  const selectedIslands=new Set((input.islands||[]).map(normalizePlace));
  return data.listings.filter((listing)=>listing.listing_kind==='excursion_package')
    .map((listing)=>{const local=normalizePlace(listing.island)===normalizePlace(island);if(!local&&(island!==input.islands?.[0]||selectedIslands.has(normalizePlace(listing.island))))return null;const matched=(listing.activity_type_slugs||[]).filter((slug)=>selected.has(slug));if(!matched.length)return null;if(listing.package_minimum_guests&&people<Number(listing.package_minimum_guests))return null;if(listing.package_maximum_guests&&people>Number(listing.package_maximum_guests))return null;const operatingDays=(listing.operating_days||[0,1,2,3,4,5,6]).map(Number);const eligibleDates=dates.filter((date)=>operatingDays.includes(new Date(`${date}T12:00:00Z`).getUTCDay()));if(!eligibleDates.length)return null;const travelDate=local?eligibleDates[0]:eligibleDates.find((date)=>findRoutes(data.transferRoutes||[],{from:island,to:listing.island,date,adults:input.adults,children:input.children}).length&&findRoutes(data.transferRoutes||[],{from:listing.island,to:island,date,adults:input.adults,children:input.children}).length);if(!travelDate)return null;
      const liveDates=local?eligibleDates:[travelDate];const live=[...slots.values()].filter((slot)=>slot.listing_id===listing.id&&liveDates.includes(slot.available_date)&&Number(slot.remaining_spaces)>=people).sort((a,b)=>a.available_date.localeCompare(b.available_date));const slot=live[0];const calculated=listingPrice(listing,input,{stayDate:slot?.available_date||travelDate});const request=!slot||calculated.price==null;const labels=matched.map((slug)=>activityTypeFor(data,slug).name);const all=matched.length===selected.size;const detail=all?`Matches all ${selected.size} of your activities`:`Matches ${matched.length} of your ${selected.size} activities`;
      const includedPickup=(listing.package_transfer_options||[]).filter((option)=>option.direction==='pickup'&&option.availability==='included');const includedDropoff=(listing.package_transfer_options||[]).filter((option)=>option.direction==='dropoff'&&option.availability==='included');
      const outbound=local?null:transferCandidates(data,input,island,listing.island,travelDate)[0];const inbound=local?null:transferCandidates(data,input,listing.island,island,travelDate)[0];const requiredTransferItems=local?[]:[...(outbound?.items||[]),...(inbound?.items||[])];const requiredTransferPrice=local?0:Number(outbound?.price||0)+Number(inbound?.price||0);
      return baseItem(listing,{...input,data},{itemKind:'package',date:slot?.available_date||travelDate,time:slot?.start_time||listing.start_time?.slice(0,5)||null,endTime:slot?.end_time?.slice(0,5)||listing.end_time?.slice(0,5)||null,availabilityId:request?null:slot?.id,adults:input.adults,children:input.children,rooms:1,pickupPoint:includedPickup.length===1?includedPickup[0].location:null,dropoffPoint:includedDropoff.length===1?includedDropoff[0].location:null,price:calculated.price,serviceRequiredPrice:calculated.price,priceBreakdown:calculated.breakdown,requiredTransferItems,requiredTransferPrice,priceMath:calculated.priceMath,availabilityMode:request?'request':'live',availability:request?'Availability confirmation required':`${slot.remaining_spaces} spaces`,detail:`${detail} · ${labels.join(' · ')}${local?'':` · Based on ${listing.island}; published outbound and return route costs included in comparison`}`,matchCount:matched.length,selectedActivityCount:selected.size,matchedActivitySlugs:matched,transportRequired:!local,locationPriority:local?0:1,stayIsland:island,priceNote:'Package activities are descriptors and are priced once. Required route costs are separate trip items and optional extras are excluded until selected.'});
    }).filter(Boolean).sort((a,b)=>b.matchCount-a.matchCount||lowestKnownPriceFirst(candidateWrapper(a),candidateWrapper(b))||a.locationPriority-b.locationPriority);
}

function transferCandidates(data,input,from,to,date){
  return findRoutes(data.transferRoutes||[],{from,to,date,adults:input.adults,children:input.children}).map((option)=>{
    const items=option.legs.map((leg)=>{const listing=data.listings.find((item)=>item.id===leg.listing_id)||{id:leg.listing_id,title:leg.title,business_name:leg.business_name,island:from,category:'transfer',currency:leg.currency,price_unit:leg.pricing_model==='private_fixed'?'per_boat':'per_person',price:leg.pricing_model==='private_fixed'?leg.private_price:leg.adult_price,is_verified:true,summary:leg.summary,cover_image_path:leg.cover_image_path};const price=quoteTotal(listing,leg.calculated_price,{stayDate:date});return baseItem(listing,{...input,data},{itemKind:'transfer',date,time:leg.departure_time,adults:input.adults,children:input.children,rooms:1,price,currency:leg.currency,priceMath:`Published ${leg.pricing_model.replaceAll('_',' ')} route price`,priceUnit:leg.pricing_model==='private_fixed'?'per_boat':'per_person',pickupPoint:leg.origin_name,dropoffPoint:leg.destination_name,availabilityMode:'live',availability:'Published route',detail:`${leg.origin_name} → ${leg.destination_name} · ${leg.departure_time.slice(0,5)}`});});
    return{price:items.reduce((sum,item)=>sum+item.price,0),currency:option.currency,detail:`${from} → ${to} · ${option.legs.length} leg${option.legs.length===1?'':'s'}`,items};
  });
}

function candidateWrapper(item){const items=[item,...(item.requiredTransferItems||[])];const priced=items.every((entry)=>Number.isFinite(entry.price));return{price:priced?items.reduce((sum,entry)=>sum+entry.price,0):null,currency:item.currency,detail:item.detail,items};}

function candidateProviders(candidate){return new Set(candidate.items.map((item)=>item.businessId||item.businessName).filter(Boolean));}
function knownPrice(candidate){return Number.isFinite(candidate.price)?candidate.price:Number.POSITIVE_INFINITY;}

export function applyRecommendationMode(segments,mode='best_value'){
  const selectedProviders=new Set();
  segments.forEach((segment)=>{
    if(!segment.candidates.length)return;const lowest=Math.min(...segment.candidates.map(knownPrice));
    segment.candidates.sort((a,b)=>{
      if(mode==='fewer_providers'){
        const aReuse=[...candidateProviders(a)].some((provider)=>selectedProviders.has(provider));const bReuse=[...candidateProviders(b)].some((provider)=>selectedProviders.has(provider));
        const aReasonable=knownPrice(a)<=lowest*1.15;const bReasonable=knownPrice(b)<=lowest*1.15;const aPreferred=aReuse&&aReasonable;const bPreferred=bReuse&&bReasonable;if(aPreferred!==bPreferred)return aPreferred?-1:1;
      }
      if(mode==='best_value'){
        const score=(candidate)=>{const first=candidate.items[0]||{};return(Number.isFinite(candidate.price)?0:1000000)+Number(first.availabilityMode==='request')*5000+Number(Boolean(first.transportRequired))*2500+candidate.items.length*100+knownPrice(candidate)-Number(first.score||0)*1500;};
        const difference=score(a)-score(b);if(difference)return difference;
      }
      return lowestKnownPriceFirst(a,b);
    });
    segment.recommended=0;if(segment.required)segment.selected=0;
    if(segment.selected!=null)candidateProviders(segment.candidates[segment.selected]).forEach((provider)=>selectedProviders.add(provider));
  });
  return segments;
}

function explanationForSegment(segment){
  if(segment.selected==null||!segment.candidates[segment.selected])return null;const chosen=segment.candidates[segment.selected];const item=chosen.items[0];const known=Number.isFinite(chosen.price);const alternatives=segment.candidates.filter((_,index)=>index!==segment.selected).slice(0,4).map((candidate)=>{const other=candidate.items[0];let reason='Another valid published option.';if(!Number.isFinite(candidate.price))reason='Price confirmation is required, so it cannot beat a confirmed total.';else if(known){const difference=candidate.price-chosen.price;reason=difference>0?`${item.currency} ${Math.abs(difference).toFixed(2)} more for the complete required total.`:difference<0?`${item.currency} ${Math.abs(difference).toFixed(2)} less; you can choose it instead.`:'Same complete required total.';}if(other?.transportRequired)reason+=` Required transport from ${other.stayIsland} is included in this comparison.`;return{name:other?.businessName||other?.title||'Alternative',listingTitle:other?.title,total:Number.isFinite(candidate.price)?candidate.price:null,currency:candidate.currency,reason};});
  let reason;if(!known)reason='I selected this available marketplace match, but its price still requires operator confirmation.';
  else if(segment.kind==='accommodation'){
    const matches=[];
    if(item.requestedStayPreference!=='none'&&item.stayMatches&&item.stayLocationClass)matches.push(`${item.stayLocationClass.replaceAll('_',' ')} location`);
    if(item.requestedRoomPreference!=='none'&&item.roomMatches&&item.roomComfortClass)matches.push(`${item.roomComfortClass} room`);
    reason=matches.length?`I selected ${item.businessName} because its available ${item.roomName||'room'} matches your ${matches.join(' and ')} preference while keeping the complete required price competitive.`:`I selected ${item.businessName} because it is the strongest available room and complete-price match for your dates and group.`;
  }
  else if(segment.kind==='transfer')reason=`I selected ${item.businessName} because it is the lowest confirmed published route matching this direction and date.`;
  else if(item.transportRequired)reason=`I selected ${item.businessName} after adding the required outbound and return transport from ${item.stayIsland}; the complete required total is ${item.currency} ${chosen.price.toFixed(2)}.`;
  else if(segment.kind==='package')reason=`I selected this package because it matches ${item.matchCount||0} selected activities and has the strongest structured price, location and availability result in the chosen recommendation mode.`;
  else reason=`I selected ${item.businessName} because its complete required price is the strongest confirmed match for this activity, date, capacity and location.`;
  const cheaperHeadline=alternatives.find((alternative)=>{const candidate=segment.candidates.find((entry)=>entry.items[0]?.businessName===alternative.name);return candidate&&Number(candidate.items[0]?.serviceRequiredPrice)<Number(item.serviceRequiredPrice)&&candidate.price>chosen.price;});
  if(cheaperHeadline)reason+=` ${cheaperHeadline.name} shows a lower service price, but loses after its required transport and charges are included.`;
  return{title:`Why I chose ${item.businessName||item.title}`,reason,total:known?chosen.price:null,currency:chosen.currency,alternatives};
}

function packageCovers(segment,item){
  return segment.kind==='activity'&&!segment.candidates.length&&item.itemKind==='package'&&normalizePlace(item.stayIsland||item.island)===normalizePlace(segment.island)&&(item.matchedActivitySlugs||[]).includes(segment.activityTypeSlug)&&(segment.activityQuantity===1||item.date===segment.plannedDate);
}
export function recalculateJourney(journey){
  const items=journey.segments.flatMap((segment)=>segment.selected==null?[]:(segment.candidates[segment.selected]?.items||[]));journey.selectedItems=items;journey.segments.forEach(segment=>{segment.coveredByPackage=Boolean(journey.autoSelectPackageOnly&&items.some(item=>packageCovers(segment,item)));});journey.gaps=journey.segments.filter((segment)=>segment.required&&!segment.coveredByPackage&&(segment.selected==null||!segment.candidates.length)).map((segment)=>segment.gapMessage||segment.title);journey.complete=!journey.gaps.length;journey.confirmationRequired=items.filter((item)=>item.availabilityMode==='request').length;journey.pendingPriceItems=items.filter((item)=>!Number.isFinite(item.price)).length;journey.missingPriceItems=journey.segments.filter((segment)=>segment.required&&!segment.coveredByPackage&&!segment.candidates.length).length;journey.totals=items.reduce((map,item)=>{if(Number.isFinite(item.price))map.set(item.currency,(map.get(item.currency)||0)+item.price);return map;},new Map());
  journey.segments.forEach((segment)=>{segment.explanation=explanationForSegment(segment);});const providers=new Set(items.map((item)=>item.businessId||item.businessName).filter(Boolean));journey.tripExplanation=journey.segments.filter((segment)=>segment.explanation).map((segment)=>({title:segment.candidates[segment.selected]?.items[0]?.title||segment.title,provider:segment.candidates[segment.selected]?.items[0]?.businessName,reason:segment.explanation.reason}));journey.providerExplanation=providers.size>1?`This plan uses ${providers.size} providers because each requirement was compared independently across all eligible published businesses.`:`This plan uses one provider because it remains the strongest structured match across the selected services.`;return journey;
}

export function searchTripJourney(data,input,availability){
  const segments=[];const gaps=[];const totalNights=nightsBetween(input.startDate,input.endDate);const allocations=input.nightsByIsland||{};const allocated=input.islands.reduce((sum,island)=>sum+Number(allocations[island]||0),0);
  if(!totalNights||allocated!==totalNights||input.islands.some((island)=>Number(allocations[island])<1))throw new Error('Allocate every trip night to an island before searching.');
  let cursor=input.startDate;const islandWindows=new Map();
  input.islands.forEach((island)=>{const arrivalDate=cursor;const checkout=addDays(arrivalDate,Number(allocations[island]));islandWindows.set(normalizePlace(island),{island,arrivalDate,checkout,nights:Number(allocations[island])});const stays=accommodationCandidates(data,input,availability,island,arrivalDate,checkout);const stayGap=`No published Visit Baa accommodation currently matches ${island} for ${arrivalDate} to ${checkout}.`;segments.push({id:`stay-${island}`,kind:'accommodation',title:`Stay in ${island}`,island,required:true,candidates:stays.map(candidateWrapper),recommended:stays.length?0:null,selected:stays.length?0:null,gapMessage:stayGap,gapStatus:'Not currently listed'});if(!stays.length)gaps.push(stayGap);cursor=checkout;});
  input.islands.forEach((island)=>{const window=islandWindows.get(normalizePlace(island));packageRecommendations(data,input,availability,island,window).forEach((item,index)=>segments.push({id:`package-${normalizePlace(island)}-${item.listingId}`,kind:'package',title:index===0?`Recommended packages for ${island}`:`Another matching package for ${island}`,island,plannedDate:item.date,required:false,candidates:[candidateWrapper(item)],recommended:0,selected:null,gapMessage:null,matchCount:item.matchCount}));});
  for(let index=0;index<input.islands.length-1;index+=1){const from=input.islands[index];const to=input.islands[index+1];const date=islandWindows.get(normalizePlace(from)).checkout;const transfers=transferCandidates(data,input,from,to,date);const gapMessage=`No published Visit Baa transport route currently connects ${from} to ${to} on ${date}.`;segments.push({id:`transfer-${index}-${from}-${to}`,kind:'transfer',title:`Transport: ${from} to ${to}`,island:from,plannedDate:date,required:true,candidates:transfers,recommended:transfers.length?0:null,selected:transfers.length?0:null,gapMessage,gapStatus:'Not currently listed'});if(!transfers.length)gaps.push(gapMessage);}
  (input.activities||[]).forEach((slug)=>{
    const configured=input.activityPlan?.[slug]||{};
    const plannedIsland=input.islands.includes(configured.island)?configured.island:recommendedActivityIsland(data,input,slug);
    const window=islandWindows.get(normalizePlace(plannedIsland));if(!window)return;
    const frequency=['days','trips','times'].includes(configured.unit)?configured.unit:'days';
    const quantity=Math.max(1,Math.min(window.nights,Number(configured.quantity??configured.days)||1));
    const activityType=activityTypeFor(data,slug);
    const plannedDates=plannedActivityDates(data,input,availability,plannedIsland,window.arrivalDate,window.checkout,activityType,quantity);
    if(input.autoSelectPackageOnly&&quantity===1&&!activityCandidates(data,input,availability,plannedIsland,plannedDates[0],addDays(plannedDates[0],1),activityType).length){
      const match=datesInStay(window.arrivalDate,window.checkout).find(date=>activityCandidates(data,input,availability,plannedIsland,date,addDays(date,1),activityType).length);
      if(match)plannedDates[0]=match;
    }
    plannedDates.forEach((plannedDate,occurrenceIndex)=>{
      const activities=activityCandidates(data,input,availability,plannedIsland,plannedDate,addDays(plannedDate,1),activityType);
      const singular=frequency==='days'?'Day':frequency==='trips'?'Trip':'Time';
      const occurrenceLabel=quantity>1?`${singular} ${occurrenceIndex+1} of ${quantity}`:`1 ${singular.toLowerCase()}`;
      const gapMessage=`No published Visit Baa ${activityType.name.toLowerCase()} currently matches ${plannedIsland} on ${plannedDate} for ${occurrenceLabel.toLowerCase()}.`;
      const candidates=activities.map((item)=>candidateWrapper({...item,detail:`${item.detail} · ${occurrenceLabel}`,activityFrequency:frequency,activityOccurrence:occurrenceIndex+1,activityQuantity:quantity}));
      segments.push({id:`activities-${plannedIsland}-${slug}-${frequency}-${occurrenceIndex+1}`,kind:'activity',title:`${activityType.name} in ${plannedIsland} · ${occurrenceLabel}`,island:plannedIsland,plannedDate,required:true,candidates,recommended:activities.length?0:null,selected:activities.length?0:null,gapMessage,gapStatus:'Not currently listed',activityTypeSlug:slug,activityFrequency:frequency,activityOccurrence:occurrenceIndex+1,activityQuantity:quantity,activityDay:occurrenceIndex+1,activityDays:quantity});
      if(!activities.length)gaps.push(gapMessage);
    });
  });
  applyRecommendationMode(segments,input.recommendationMode||'best_value');
  if(input.autoSelectPackageOnly){
    // Select a package only when no standalone listing can satisfy a requested activity.
    // Prefer packages covering the most unmet choices, and never charge one package twice.
    const unmet=segments.filter(segment=>segment.kind==='activity'&&!segment.candidates.length);
    for(const segment of segments.filter(segment=>segment.kind==='package')){
      const item=segment.candidates[0]?.items[0];
      if(!item)continue;
      const matches=unmet.filter(requirement=>!requirement.coveredByPackage&&packageCovers(requirement,item));
      if(matches.length){segment.selected=0;matches.forEach(requirement=>{requirement.coveredByPackage=true;});}
    }
  }
  return recalculateJourney({segments,gaps,nights:totalNights,autoSelectPackageOnly:Boolean(input.autoSelectPackageOnly),recommendationMode:input.recommendationMode||'best_value'});
}

export function plannerDraftPayload(input,journey){return{trip:{name:'My Baa Trip',start_date:input.startDate,end_date:input.endDate,status:'draft',planner_answers:input,pickup_point:null,dropoff_point:null,adult_count:input.adults,child_count:input.children,rooms_requested:input.rooms,budget_amount:input.budget||null,budget_currency:'USD',draft_total:journey.totals.get('USD')??null,missing_services:journey.gaps},items:journey.selectedItems.map((item,index)=>({listing_id:item.listingId,item_kind:item.itemKind,planned_date:item.date||null,planned_end_date:item.endDate||null,planned_time:item.time||null,availability_id:item.availabilityId||null,room_id:item.roomId||null,rate_plan_id:item.ratePlanId||null,adult_count:item.adults,child_count:item.children,rooms_requested:item.rooms,pickup_point:item.pickupPoint||null,dropoff_point:item.dropoffPoint||null,selected:true,draft_subtotal:Number.isFinite(item.price)?item.price:null,quote_currency:item.currency,price_unit:item.priceUnit,deposit_percentage:item.depositPercentage,availability_mode:item.availabilityMode,selected_price_component_ids:[],price_snapshot:item.priceBreakdown?{version:1,listing_id:item.listingId,provider_business_id:item.businessId,currency:item.currency,lines:item.priceBreakdown.lines.map((line)=>({component_id:line.id==='main'?null:line.id,name:line.name,status:line.status,operator_price:line.rate,unit:line.unit,quantity:line.quantity,calculated_amount:line.amount,selected:line.selected})),required_total:item.priceBreakdown.requiredTotal,selected_optional_total:0,final_total:item.priceBreakdown.requiredTotal,price_pending:item.priceBreakdown.pending}:null,booking_status:'not_requested',payment_status:item.availabilityMode==='request'?'not_required':item.depositPercentage?'unpaid':'not_required',sort_order:index,note:[item.detail,item.priceMath,item.priceNote].filter(Boolean).join(' — ').slice(0,1000)||null})),requirements:journey.segments.filter((segment)=>segment.required&&!segment.coveredByPackage&&!segment.candidates.length).map((segment,index)=>({requirement_kind:segment.kind,label:segment.gapMessage,island_name:segment.island||segment.title.split(' in ').at(-1),origin_name:segment.kind==='transfer'?input.islands[Number(segment.id.split('-')[1])]:null,destination_name:segment.kind==='transfer'?input.islands[Number(segment.id.split('-')[1])+1]:null,planned_date:segment.plannedDate||null,activity_type_slug:segment.activityTypeSlug||null,status:'unmet',sort_order:index}))};}

