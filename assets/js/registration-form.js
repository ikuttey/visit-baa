// Parse explicit coordinates from a full Google Maps link locally. Never fetch
// pasted URLs or interpret the camera's @latitude,longitude as the actual pin.
export function validateGoogleMapsLink(value) {
  const input=String(value||'').trim();if(!input)return '';
  if(input.length>2048||/[\u0000-\u001f\u007f\\]/.test(input))throw new Error('Paste a valid Google Maps link.');
  let url;try{url=new URL(input);}catch{throw new Error('Paste a full Google Maps link.');}
  const long=['www.google.com','google.com','maps.google.com'].includes(url.hostname)&&
    (url.hostname==='maps.google.com' || /^\/maps(?:\/|$)/.test(url.pathname));
  const short=(url.hostname==='maps.app.goo.gl'&&/^\/[A-Za-z0-9]+\/?$/.test(url.pathname))||
    (url.hostname==='goo.gl'&&/^\/maps\/[A-Za-z0-9]+\/?$/.test(url.pathname));
  if(url.protocol!=='https:'||url.username||url.password||url.port||(!long&&!short))throw new Error('Paste a Google Maps location or share link (HTTPS).');
  return url.href;
}
export function parseGoogleMapsPin(value) {
  const input=validateGoogleMapsLink(value);if(!input)return null;
  const url=new URL(input);
  const pair=/^\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*$/;
  let path;try{path=decodeURIComponent(url.pathname);}catch{throw new Error('The Google Maps link is malformed.');}
  const data=(url.searchParams.get('data')||'')+' '+path;
  const pinned=data.match(/!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)(?:!|$|\s)/);
  const query=[url.searchParams.get('query'),url.searchParams.get('q'),path.match(/\/maps\/(?:search|place)\/([^/]+)/)?.[1]].filter(Boolean).map(x=>String(x).match(pair)).find(Boolean);
  const match=pinned||query;
  if(!match)return null; // Save location/share links without guessing coordinates.
  const latitude=Number(match[1]),longitude=Number(match[2]);
  if(!Number.isFinite(latitude)||!Number.isFinite(longitude)||Math.abs(latitude)>90||Math.abs(longitude)>180)throw new Error('The location coordinates are outside the valid range.');
  return {latitude,longitude};
}
export function googleMapsPinLink(latitude,longitude){
  if(latitude==null||longitude==null||latitude===''||longitude==='')return '';
  const lat=Number(latitude),lng=Number(longitude);
  if(!Number.isFinite(lat)||!Number.isFinite(lng)||Math.abs(lat)>90||Math.abs(lng)>180)return '';
  return 'https://www.google.com/maps/search/?api=1&query='+encodeURIComponent(lat+','+lng);
}

// Retain every step's actual DOM inputs, including selected files. Only the
// current step is shown; the final submission validates ALL applicable fields.
export function createRegistrationWizard(form,{customValidation=()=>''}={}){
  const steps=[...form.querySelectorAll('[data-business-step]')];
  const previous=form.querySelector('#businessPrevious'), next=form.querySelector('#businessNext'), submit=form.querySelector('#businessSubmitButton');
  const progress=form.querySelector('#businessStepProgress');
  let index=0;
  function error(field,message=''){
    const errorId=field.id+'Error';
    let host=document.getElementById(errorId);
    if(!host){host=document.createElement('small');host.id=errorId;host.className='field-error';host.setAttribute('aria-live','polite');const anchor=field.type==='checkbox'?field.closest('label'):field;anchor.after(host);}
    host.textContent=message;host.hidden=!message;
    if(message){field.setAttribute('aria-invalid','true');const ids=new Set((field.getAttribute('aria-describedby')||'').split(/\s+/).filter(Boolean));ids.add(errorId);field.setAttribute('aria-describedby',[...ids].join(' '));}
    else field.removeAttribute('aria-invalid');
  }
  function show(n,{focus=true}={}){
    index=Math.max(0,Math.min(steps.length-1,n));
    steps.forEach((step,i)=>{step.hidden=i!==index;});
    progress.textContent='Step '+(index+1)+' of '+steps.length+' — '+steps[index].dataset.title;
    previous.hidden=index===0;next.hidden=index===steps.length-1;submit.hidden=index!==steps.length-1;
    if(focus)steps[index].querySelector('h3')?.focus();
  }
  function validate(i){
    const fields=[...steps[i].querySelectorAll('input,select,textarea')];
    let first=null;
    for(const field of fields){
      if(field.disabled||field.closest('#businessRegistrationAgreements[hidden]'))continue;
      const value=typeof field.value==='string'?field.value.trim():'';
      let message='';
      if(field.required&&field.type!=='checkbox'&&!value)message='This field is required.';
      else if(value&&field.minLength>0&&value.length<field.minLength)message='Enter at least '+field.minLength+' characters.';
      else if(!field.validity.valid)message=field.validationMessage;
      else message=customValidation(field)||'';
      error(field,message);
      if(message&&!first)first=field;
    }
    if(first){show(i,{focus:false});first.focus();return false;}
    return true;
  }
  function advance(){if(validate(index))show(index+1);}
  next.addEventListener('click',advance);
  previous.addEventListener('click',()=>show(index-1));
  form.addEventListener('input',event=>{if(event.target.id&&event.target.hasAttribute('aria-invalid'))error(event.target);});
  form.addEventListener('change',event=>{if(event.target.id&&event.target.hasAttribute('aria-invalid'))error(event.target);});
  return {
    reset(){for(const field of form.querySelectorAll('[aria-invalid]'))error(field);show(0,{focus:false});},
    ready(){if(index<steps.length-1){advance();return false;}for(let i=0;i<steps.length;i++)if(!validate(i))return false;return true;},
    fieldError(id,message){const field=document.getElementById(id);if(!field)return;const i=steps.findIndex(step=>step.contains(field));if(i>=0)show(i,{focus:false});error(field,message);field.focus();}
  };
}

// Empty, untouched fields only; a deliberate clear counts as an edit.
export function fillUntouchedContact(fields,values,dirty){
  for(const [id,value] of Object.entries(values)){
    const field=fields(id);
    if(field&&!dirty.has(id)&&!field.value&&value)field.value=value;
  }
}
