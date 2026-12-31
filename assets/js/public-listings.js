import { maldivesToday } from './maldives-date.js';
import { requirePublicSupabase, requireSupabase, showConfigurationNotice } from './supabase-client.js';
import { clear, createElement, emptyState, formatMoney, setMessage, statusLabel } from './ui.js';
import { renderPublicListingMedia } from './public-media.js';
import { POPULAR_FACILITIES } from './facilities-config.js';
import { facilityQueryAliases } from './facilities-ui.js';
import { availabilityLabel, nightsBetween, nonNegativeInteger, positiveInteger, quoteSummary, validDate } from './marketplace.js';
import { calculateListingPrice, priceUnitLabel, standardRoomStaySubtotal } from './pricing.js';
import { listingKindLabel, LISTING_CATEGORIES, EXPERIENCE_CATEGORIES, supportsActivityFilters } from './service-catalogs.js';

const PAGE_SIZE = 12;
const state = { listings: [], total: 0, page: 0, map: null, rooms: [], inventory: [], availability: [], eligibility: null, querySequence: 0,activityTypes:[] };
const grid = document.getElementById('listingGrid');
const message = document.getElementById('listingsMessage');
const summary = document.getElementById('resultsSummary');
const listingPriceLabel=(listing)=>listing.price==null||listing.price_unit==='price_on_request'?'Price on request':`${formatMoney(listing.price,listing.currency)} ${priceUnitLabel(listing.price_unit).toLowerCase()}`;
const islandFilter = document.getElementById('islandFilter');
const categoryFilter = document.getElementById('categoryFilter');
const sortFilter = document.getElementById('sortFilter');
const advanced = document.getElementById('advancedFilters');
const mapContainer = document.getElementById('listingMap');
const ISLAND_SERVICE_TABS=[['','All'],['accommodation','Stay'],['excursion','Excursions'],['conservation_experience','Conservation'],['transfer','Transport']];

function control(id) { return document.getElementById(id); }
function renderIslandServiceTabs(){const host=control('islandServiceTabs');host.hidden=!islandFilter.value;clear(host);if(host.hidden)return;ISLAND_SERVICE_TABS.forEach(([value,label])=>{const button=createElement('button',{className:`service-tab${categoryFilter.value===value?' active':''}`,text:label,attrs:{type:'button'}});button.addEventListener('click',()=>{categoryFilter.value=value;renderFacilityFilters();toggleCategoryFields();renderIslandServiceTabs();loadResults();});host.append(button);});}
function selectedFacilities() { return [...document.querySelectorAll('#facilityFilters input:checked')].map((input) => input.value); }
function optionalModelMissing(error) { return ['42P01','42703','PGRST205'].includes(error?.code); }
function postgresArrayValue(value) { return `{"${String(value).replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"}`; }

function currentSearch() {
  return {
    query:control('searchFilter').value.trim(),island: islandFilter.value, category: categoryFilter.value,listingType:control('listingTypeFilter').value,activity:control('activityFilter').value, sort: sortFilter.value,
    checkin: control('checkinFilter').value, checkout: control('checkoutFilter').value, date: control('dateFilter').value,
    adults: positiveInteger(control('adultsFilter').value), children: nonNegativeInteger(control('childrenFilter').value),
    rooms: positiveInteger(control('roomsFilter').value), minPrice: control('minPriceFilter').value,
    maxPrice: control('maxPriceFilter').value, facilities: selectedFacilities()
  };
}

function updateUrl(search) {
  const params = new URLSearchParams();
  for (const key of ['query','island','category','listingType','activity','sort','checkin','checkout','date','minPrice','maxPrice']) if (search[key]) params.set(key, search[key]);
  params.set('adults', String(search.adults));
  if (search.children) params.set('children', String(search.children));
  if (search.rooms !== 1) params.set('rooms', String(search.rooms));
  if (search.facilities.length) params.set('facilities', search.facilities.join('|'));
  history.replaceState(null, '', `${location.pathname}${params.size ? `?${params}` : ''}`);
}

function renderFacilityFilters(selected = []) {
  const container = control('facilityFilters'); clear(container);
  const options = POPULAR_FACILITIES[categoryFilter.value] || [];
  if (!options.length) return container.append(createElement('span', { className: 'help', text: 'Choose a category to see relevant facility filters.' }));
  options.slice(0, 10).forEach((facility) => {
    const input = createElement('input', { attrs: { type: 'checkbox', value: facility } });
    input.checked = selected.includes(facility);
    container.append(createElement('label', { className: 'facility-option compact', children: [input, createElement('span', { text: facility })] }));
  });
}

function toggleCategoryFields() {
  const accommodation = categoryFilter.value === 'accommodation';
  const transfer = categoryFilter.value === 'transfer';
  document.querySelectorAll('.accommodation-search-field').forEach((field) => { field.hidden = !accommodation; });
  document.querySelectorAll('.activity-search-field').forEach((field) => { field.hidden = accommodation; });
  control('childrenFilter').closest('.field').hidden = !accommodation;
  document.querySelector('label[for="adultsFilter"]').textContent = accommodation ? 'Adults' : (transfer ? 'Passengers' : 'Guests');
  document.querySelector('label[for="dateFilter"]').textContent = transfer ? 'Travel date' : 'Activity date';
  if (!accommodation) { control('childrenFilter').value = '0'; control('roomsFilter').value = '1'; }
  const activityFilters=supportsActivityFilters(categoryFilter.value);
  control('listingTypeFilter').hidden=!activityFilters;control('activityFilter').hidden=!activityFilters;
  if(!activityFilters){control('listingTypeFilter').value='';control('activityFilter').value='';}
}

async function loadActivityCatalog(){
  const {data,error}=await requirePublicSupabase().from('public_activity_types').select('slug,name,sort_order').order('sort_order');if(error&&!optionalModelMissing(error))throw error;state.activityTypes=data||[];const select=control('activityFilter');const wanted=new URLSearchParams(location.search).get('activity')||'';select.replaceChildren(new Option('All activities',''),...state.activityTypes.map((item)=>new Option(item.name,item.slug)));select.value=wanted;
}

function hydrateFromUrl() {
  const params = new URLSearchParams(location.search);
  islandFilter.value = params.get('island') || '';
  const requestedCategory=params.get('category');
  categoryFilter.value = LISTING_CATEGORIES.includes(requestedCategory) ? requestedCategory : (requestedCategory==='packages'?'excursion':'');
  control('searchFilter').value=params.get('query')||'';control('listingTypeFilter').value=requestedCategory==='packages'?'packages':(params.get('listingType')||'');control('activityFilter').value=params.get('activity')||'';
  sortFilter.value = params.get('sort') || 'recommended';
  control('checkinFilter').value = params.get('checkin') || '';
  control('checkoutFilter').value = params.get('checkout') || '';
  control('dateFilter').value = params.get('date') || '';
  control('adultsFilter').value = params.get('adults') || params.get('guests') || '1';
  control('childrenFilter').value = params.get('children') || '0';
  control('roomsFilter').value = params.get('rooms') || '1';
  control('minPriceFilter').value = params.get('minPrice') || '';
  control('maxPriceFilter').value = params.get('maxPrice') || '';
  ['checkinFilter','checkoutFilter','dateFilter'].forEach((id) => { control(id).min = maldivesToday(); });
  renderFacilityFilters((params.get('facilities') || '').split('|').filter(Boolean));
  toggleCategoryFields();
}

async function eligibleListingIds(search) {
  state.rooms = []; state.inventory = []; state.eligibility = null;
  const client = requirePublicSupabase();
  if (search.category === 'accommodation' && validDate(search.checkin) && validDate(search.checkout)) {
    const nights = nightsBetween(search.checkin, search.checkout);
    if (!nights) return [];
    const adultsPerRoom = Math.ceil(search.adults / search.rooms);
    const childrenPerRoom = Math.ceil(search.children / search.rooms);
    const { data: rooms, error: roomError } = await client.from('public_accommodation_rooms').select('*')
      .gte('adult_capacity', adultsPerRoom).gte('child_capacity', childrenPerRoom).gte('maximum_guests', adultsPerRoom + childrenPerRoom);
    if (roomError && !optionalModelMissing(roomError)) throw roomError;
    state.rooms = rooms || [];
    if (state.rooms.length) {
      const { data: inventory, error: inventoryError } = await client.from('public_room_availability').select('*')
        .in('room_id', state.rooms.map((room) => room.id)).gte('available_date', search.checkin).lt('available_date', search.checkout)
        .gte('available_quantity', search.rooms);
      if (inventoryError && !optionalModelMissing(inventoryError)) throw inventoryError;
      state.inventory = inventory || [];
    }
    const days = new Map();
    state.inventory.forEach((item) => {
      if (!days.has(item.room_id)) days.set(item.room_id, new Set());
      days.get(item.room_id).add(item.available_date);
    });
    const eligibleRooms = new Set([...days].filter(([, dates]) => dates.size === nights).map(([roomId]) => roomId));
    state.rooms = state.rooms.filter((room) => eligibleRooms.has(room.id));
    const ids = new Set(state.rooms.map((room) => room.listing_id));
    const legacyResult = await client.from('public_availability').select('listing_id,available_date').gte('available_date', search.checkin).lt('available_date', search.checkout)
      .is('start_time', null).gte('remaining_spaces', search.rooms);
    if (legacyResult.error) throw legacyResult.error;
    const legacyDays = new Map();
    (legacyResult.data || []).forEach((item) => { if (!legacyDays.has(item.listing_id)) legacyDays.set(item.listing_id, new Set()); legacyDays.get(item.listing_id).add(item.available_date); });
    for (const [listingId, dates] of legacyDays) if (dates.size === nights) ids.add(listingId);
    const eligibleIds = [...ids]; state.eligibility = new Set(eligibleIds); return eligibleIds;
  }
  if (search.category !== 'accommodation' && validDate(search.date)) {
    const guests = search.adults + search.children;
    const { data, error } = await client.from('public_availability').select('listing_id,remaining_spaces,start_time')
      .eq('available_date', search.date);
    if (error) throw error;
    const ids = new Set((data || []).filter((slot) => Number(slot.remaining_spaces) >= (search.category ? guests : (slot.start_time ? guests : search.rooms))).map((slot) => slot.listing_id));
    if (!search.category) {
      const adultsPerRoom = Math.ceil(search.adults / search.rooms);
      const childrenPerRoom = Math.ceil(search.children / search.rooms);
      const roomResult = await client.from('public_accommodation_rooms').select('*')
        .gte('adult_capacity', adultsPerRoom).gte('child_capacity', childrenPerRoom).gte('maximum_guests', adultsPerRoom + childrenPerRoom);
      if (roomResult.error && !optionalModelMissing(roomResult.error)) throw roomResult.error;
      state.rooms = roomResult.data || [];
      if (state.rooms.length) {
        const inventoryResult = await client.from('public_room_availability').select('*').in('room_id', state.rooms.map((room) => room.id))
          .eq('available_date', search.date).gte('available_quantity', search.rooms);
        if (inventoryResult.error && !optionalModelMissing(inventoryResult.error)) throw inventoryResult.error;
        state.inventory = inventoryResult.data || [];
        const availableRooms = new Set(state.inventory.map((item) => item.room_id));
        state.rooms.filter((room) => availableRooms.has(room.id)).forEach((room) => ids.add(room.listing_id));
      }
    }
    const eligibleIds = [...ids]; state.eligibility = new Set(eligibleIds); return eligibleIds;
  }
  return null;
}

function buildListingQuery(search, eligibleIds, { includePickup = true } = {}) {
  let query = requirePublicSupabase().from('public_listings').select('*', { count: 'exact' });
  if (search.island) query = includePickup ? query.or(`island.eq.${search.island},pickup_location_names.cs.{"${search.island}"}`) : query.eq('island',search.island);
  if(search.category==='packages')query=query.eq('listing_kind','excursion_package');
  else if (search.category) query = query.eq('category', search.category);
  if(search.listingType==='packages')query=query.eq('listing_kind','excursion_package');
  else if(search.listingType==='individual')query=query.in('category',EXPERIENCE_CATEGORIES).neq('listing_kind','excursion_package');
  if(search.activity)query=query.contains('activity_type_slugs',[search.activity]);
  if(search.query){const term=search.query.replaceAll(/[,%()]/g,' ').trim();term.split(/\s+/).filter(Boolean).forEach((part)=>{query=query.ilike('search_text',`%${part}%`);});}
  if (search.category === 'accommodation' && (validDate(search.checkin) || validDate(search.date))) query = query.gte('maximum_guests', Math.ceil((search.adults + search.children) / search.rooms));
  if (search.minPrice !== '') query = query.gte('price', Number(search.minPrice));
  if (search.maxPrice !== '') query = query.lte('price', Number(search.maxPrice));
  search.facilities.forEach((facility) => {
    const alternatives = facilityQueryAliases(facility).map((alias) => `amenities.cs.${postgresArrayValue(alias)}`);
    query = query.or(alternatives.join(','));
  });
  if (eligibleIds) query = query.in('id', eligibleIds);
  if (search.sort === 'price_asc') query = query.order('price', { ascending: true });
  else if (search.sort === 'price_desc') query = query.order('price', { ascending: false });
  else query = query.order('updated_at', { ascending: false });
  return query.range(state.page * PAGE_SIZE, state.page * PAGE_SIZE + PAGE_SIZE - 1);
}

async function loadResults({ append = false } = {}) {
  const search = currentSearch();
  const sequence = ++state.querySequence;
  if ((search.checkin && !search.checkout) || (!search.checkin && search.checkout)) return setMessage(message, 'Choose both check-in and check-out.', 'error');
  if (validDate(search.checkin) && validDate(search.checkout) && nightsBetween(search.checkin, search.checkout) < 1) return setMessage(message, 'Check-out must be after check-in.', 'error');
  if (search.minPrice !== '' && search.maxPrice !== '' && Number(search.minPrice) > Number(search.maxPrice)) return setMessage(message, 'Minimum price cannot be higher than maximum price.', 'error');
  if (!append) { state.page = 0; state.listings = []; }
  updateUrl(search); setMessage(message, append ? 'Loading more listings…' : 'Searching approved listings…', 'loading');
  try {
    const eligibleIds = await eligibleListingIds(search);
    if (sequence !== state.querySequence) return;
    if (Array.isArray(eligibleIds) && !eligibleIds.length) { state.total = 0; state.listings = []; await render(); setMessage(message); return; }
    let result = await buildListingQuery(search, eligibleIds);
    if (result.error?.code === '42703' && search.island) result = await buildListingQuery(search, eligibleIds, { includePickup:false });
    const { data, error, count } = result;
    if (error) throw error;
    if (sequence !== state.querySequence) return;
    state.total = count || 0;
    state.listings = append ? [...state.listings, ...(data || [])] : (data || []);
    if(search.island&&search.sort==='recommended')state.listings.sort((a,b)=>Number(a.island!==search.island)-Number(b.island!==search.island));
    await loadAvailabilityMeta(search); if (sequence !== state.querySequence) return; await render(); setMessage(message);
  } catch (error) { setMessage(message, error.message, 'error'); }
}

async function loadAvailabilityMeta(search) {
  state.availability = [];
  const ids = state.listings.filter((listing) => listing.category !== 'accommodation').map((listing) => listing.id);
  if (!ids.length) return;
  let query = requirePublicSupabase().from('public_availability').select('*').in('listing_id', ids);
  query = validDate(search.date) ? query.eq('available_date', search.date) : query.gte('available_date', maldivesToday()).limit(200);
  const { data, error } = await query.order('available_date').order('start_time');
  if (error) throw error;
  state.availability = data || [];
}

function listingSearchLink(listing) {
  const params = new URLSearchParams(location.search); params.set('id', listing.id); return `listing.html?${params}`;
}

function availabilityText(listing, search) {
  if (listing.category === 'accommodation' && validDate(search.checkin) && validDate(search.checkout)) {
    const rooms = state.rooms.filter((room) => room.listing_id === listing.id);
    if (!rooms.length) return state.eligibility?.has(listing.id) ? 'Available' : 'No rooms available';
    const remaining = Math.max(...rooms.map((room) => Math.min(...state.inventory.filter((item) => item.room_id === room.id).map((item) => item.available_quantity))));
    return availabilityLabel(remaining, search.rooms);
  }
  const slots = state.availability.filter((slot) => slot.listing_id === listing.id);
  if (!slots.length) return validDate(search.date) ? 'No availability' : 'Availability on request';
  return availabilityLabel(Math.max(...slots.map((slot) => slot.remaining_spaces)), search.adults + search.children);
}

function totalText(listing, search) {
  if (listing.category !== 'accommodation' || listing.price_unit!=='per_room_per_night' || listing.pricing_mode==='components_only' || !validDate(search.checkin) || !validDate(search.checkout)) return '';
  const nights = nightsBetween(search.checkin, search.checkout);
  const rooms = state.rooms.filter((room) => room.listing_id === listing.id);
  const dates=[];for(let date=new Date(search.checkin+'T00:00:00Z');date.toISOString().slice(0,10)<search.checkout;date.setUTCDate(date.getUTCDate()+1))dates.push(date.toISOString().slice(0,10));
  const comparable=rooms.filter(room=>room.currency===listing.currency);
  if(rooms.length&&!comparable.length)return 'Select a room to see its price in the room currency';
  if(!rooms.length&&listing.price==null&&listing.price_per_night==null)return 'Price on request';
  const subtotal=comparable.length?Math.min(...comparable.map(room=>standardRoomStaySubtotal(room,dates,search.rooms,state.inventory))):null;
  const quote = quoteSummary(listing, { nights, rooms: search.rooms, guests: search.adults + search.children, unitPrice:subtotal==null?null:subtotal/(nights*search.rooms) });
  return `${nights} night${nights === 1 ? '' : 's'} · from ${formatMoney(quote.total, listing.currency)} estimated total (standard rate)`;
}

async function render() {
  clear(grid); const search = currentSearch();
  summary.textContent = state.total ? `${state.total} approved listing${state.total === 1 ? '' : 's'} found` : '';
  control('loadMoreListings').hidden = state.listings.length >= state.total;
  if (!state.listings.length) {
    grid.append(emptyState(state.eligibility ? 'No availability for these dates' : 'No approved listings found', state.eligibility ? 'Try different dates, traveler numbers, or another category.' : 'Try another island, category, price, or facility filter.'));
    renderMap(); return;
  }
  for (const listing of state.listings) {
    const media = createElement('div', { className: 'listing-card-media' }); await renderPublicListingMedia(media, listing);
    const link = createElement('a', { className: 'button secondary', text: listing.is_package?'View Package →':'View details →', attrs: { href: listingSearchLink(listing) } });
    const add=createElement('button',{className:'button aqua',text:'Add to My Baa Trip',attrs:{type:'button'}});add.addEventListener('click',()=>addToTrip(listing,add));
    const businessLink = createElement('a', { className: 'business-link', text: listing.business_name, attrs: { href: `business.html?id=${encodeURIComponent(listing.business_id)}` } });
    const total = totalText(listing, search);const calculated=calculateListingPrice(listing,{adults:search.adults,children:search.children,rooms:search.rooms,nights:validDate(search.checkin)&&validDate(search.checkout)?nightsBetween(search.checkin,search.checkout):1});const publicPrice=listing.category==='accommodation'&&listing.price_unit==='per_room_per_night'&&listing.pricing_mode!=='components_only'?(total||listingPriceLabel(listing)):calculated.total==null?listingPriceLabel(listing):`${formatMoney(calculated.total,listing.currency)} total for your group`;
    grid.append(createElement('article', { className: 'listing-card', children: [media, createElement('div', { className: 'listing-card-body', children: [
      createElement('span', { className: 'eyebrow', text: listingKindLabel(listing).toUpperCase() }), createElement('h3', { text: listing.title }),
      createElement('div', { className: 'listing-meta', children: [createElement('span', { text: listing.island }),createElement('span',{text:'Provided by'}), businessLink, listing.is_verified ? createElement('span', { className: 'verified-label', text: '✓ Verified by Visit Baa' }) : null] }),
      listing.activity_type_slugs?.length?createElement('p',{className:'package-activity-list',text:listing.activity_type_slugs.map((slug)=>state.activityTypes.find((item)=>item.slug===slug)?.name||slug.replaceAll('-',' ')).join(' · ')}):null,
      listing.is_package?createElement('strong',{className:'package-count',text:`${listing.activity_type_slugs.length} experiences included${listing.duration_minutes?` · ${listing.duration_minutes>=360?'Full day':`${listing.duration_minutes} minutes`}`:''}`}):null,
      createElement('p', { text: listing.summary }), createElement('div', { className: 'availability-status', text: availabilityText(listing, search) }),
      listing.island===search.island?createElement('small',{className:'location-priority local',text:`Operates from ${search.island}`}):search.island?createElement('small',{className:'location-priority pickup',text:`Pickup available from ${search.island} · operates from ${listing.island}`}):null,
      createElement('div', { className: 'price', text: publicPrice }),
      createElement('div', { className: 'form-actions', children: [link,add] })
    ] })] }));
  }
  renderMap();
}

async function addToTrip(listing,button){
  const plannedDate=control('dateFilter').value||null;
  try{const auth=await requireSupabase().auth.getUser();if(auth.data?.user){let result=await requireSupabase().from('trips').select('id').eq('user_id',auth.data.user.id).eq('status','draft').order('updated_at',{ascending:false}).limit(1).maybeSingle();if(result.error)throw result.error;let trip=result.data;if(!trip){const id=crypto.randomUUID();const inserted=await requireSupabase().from('trips').insert({id,user_id:auth.data.user.id,name:'My Baa Trip'});if(inserted.error)throw inserted.error;trip={id};}const saved=await requireSupabase().from('trip_items').upsert({trip_id:trip.id,listing_id:listing.id,item_kind:listing.is_package?'package':listing.category==='transfer'?'transfer':listing.category==='accommodation'?'accommodation':'activity',planned_date:plannedDate},{onConflict:'trip_id,listing_id,planned_date,planned_time'});if(saved.error)throw saved.error;}else throw new Error('LOCAL_DRAFT');}
  catch{const items=JSON.parse(localStorage.getItem('baa_trip_items')||'[]').filter((item)=>item.listingId!==listing.id||item.plannedDate!==plannedDate);items.push({listingId:listing.id,title:listing.title,businessName:listing.business_name,island:listing.island,category:listing.category,listingKind:listing.listing_kind,plannedDate});localStorage.setItem('baa_trip_items',JSON.stringify(items));}
  button.textContent='Added to My Baa Trip';button.disabled=true;
}

function renderMap() {
  if (mapContainer.hidden) return;
  if (!window.L) {
    mapContainer.replaceChildren(emptyState('Map could not load', 'The listing view still works. Check your connection and try again.'));
    return;
  }
  const located = state.listings.filter((listing) => Number.isFinite(Number(listing.latitude)) && Number.isFinite(Number(listing.longitude)));
  if (!located.length) {
    if (state.map) { state.map.remove(); state.map = null; }
    mapContainer.replaceChildren(emptyState('No mapped locations', 'Verified operators can add coordinates from their business profile.')); return;
  }
  if (state.map) state.map.remove();
  mapContainer.replaceChildren();
  state.map = window.L.map(mapContainer).setView([Number(located[0].latitude), Number(located[0].longitude)], 11);
  window.L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png', { attribution: '&copy; OpenStreetMap contributors', maxZoom: 18 }).addTo(state.map);
  const bounds = [];
  located.forEach((listing) => {
    const point = [Number(listing.latitude), Number(listing.longitude)]; bounds.push(point);
    const popup = document.createElement('div');
    popup.append(createElement('strong', { text: listing.title }), document.createElement('br'), createElement('a', { text: 'View listing', attrs: { href: listingSearchLink(listing) } }));
    window.L.marker(point).addTo(state.map).bindPopup(popup);
  });
  if (bounds.length > 1) state.map.fitBounds(bounds, { padding: [24, 24] });
}

function bindEvents() {
  categoryFilter.addEventListener('change', () => { renderFacilityFilters(); toggleCategoryFields();renderIslandServiceTabs(); loadResults(); });
  control('listingTypeFilter').addEventListener('change',()=>loadResults());control('activityFilter').addEventListener('change',()=>loadResults());control('searchFilter').addEventListener('search',()=>loadResults());control('searchFilter').addEventListener('keydown',(event)=>{if(event.key==='Enter'){event.preventDefault();loadResults();}});
  control('toggleFilters').addEventListener('click', () => { advanced.hidden = !advanced.hidden; control('toggleFilters').setAttribute('aria-expanded', String(!advanced.hidden)); });
  control('toggleMap').addEventListener('click', () => {
    mapContainer.hidden = !mapContainer.hidden; control('toggleMap').setAttribute('aria-expanded', String(!mapContainer.hidden));
    control('toggleMap').textContent = mapContainer.hidden ? 'Show map' : 'Hide map'; renderMap();
  });
  control('applyFilters').addEventListener('click', () => loadResults());
  advanced.addEventListener('keydown', (event) => { if (event.key === 'Enter' && event.target.matches('input,select')) { event.preventDefault(); loadResults(); } });
  islandFilter.addEventListener('change', () => {renderIslandServiceTabs();loadResults();});
  sortFilter.addEventListener('change', () => loadResults());
  control('clearFilters').addEventListener('click', () => {
    [islandFilter, categoryFilter,control('listingTypeFilter'),control('activityFilter'),control('searchFilter')].forEach((input) => { input.value = ''; }); sortFilter.value = 'recommended';
    advanced.querySelectorAll('input').forEach((input) => {
      if (['minPriceFilter','maxPriceFilter'].includes(input.id)) input.value = '';
      else input.value = input.type === 'number' ? (input.id === 'childrenFilter' ? '0' : '1') : '';
    });
    renderFacilityFilters(); toggleCategoryFields();renderIslandServiceTabs(); loadResults();
  });
  control('loadMoreListings').addEventListener('click', () => { state.page += 1; loadResults({ append: true }); });
}

async function init() {
  if (showConfigurationNotice(control('configMessage'))) return grid.append(emptyState('Listings will appear after setup', 'Connect Supabase and approve the first operator listing.'));
  await loadActivityCatalog();hydrateFromUrl();renderIslandServiceTabs(); bindEvents();
  await loadResults();
}

init();

