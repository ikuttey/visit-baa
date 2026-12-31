// Civil booking dates are based on Baa Atoll time, not the visitor's device zone.
// Date-only arithmetic intentionally uses UTC as a neutral calendar carrier.
const formatter=new Intl.DateTimeFormat('en-CA',{timeZone:'Indian/Maldives',year:'numeric',month:'2-digit',day:'2-digit',calendar:'gregory',numberingSystem:'latn'});
export function maldivesToday(instant=new Date()){
  const parts=Object.fromEntries(formatter.formatToParts(instant).map(({type,value})=>[type,value]));
  return `${parts.year}-${parts.month}-${parts.day}`;
}
export function addCalendarDays(date,days){
  const value=new Date(`${date}T12:00:00Z`);
  value.setUTCDate(value.getUTCDate()+days);
  return value.toISOString().slice(0,10);
}
