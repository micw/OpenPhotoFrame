'use strict';
// The settings form. It reaches the frame only through `adapter`, which the page
// loads first.
let cfg=null;       // settings as last read from the frame
let baseline=null;  // form values as last read; only differences are saved

/* ---- load ---- */
async function load(){
  try{
    cfg=await adapter.load(); applyConfig(cfg); baseline=collect();
    return true;
  }catch(e){
    baseline=null;
    toast('Could not load the settings. Reload this page. '+e.message,'err');
    return false;
  }
}

function addAlbum(album={}){
  const row=document.getElementById('album-template').content.firstElementChild.cloneNode(true);
  const [url,description,enabled]=row.querySelectorAll('input');
  url.value=album.url||'';
  description.value=album.description||'';
  enabled.checked=album.enabled!==false;
  row.querySelector('button').addEventListener('click',()=>row.remove());
  document.getElementById('album-list').appendChild(row);
  return url;
}
function applyConfig(c){
  // Source
  const src=c.active_source||'';
  // Keep a source that this page cannot select, such as Device Photos.
  const editable=['','icloud_album','nextcloud_link'].includes(src);
  document.getElementById('opt-frame').style.display=editable?'none':'';
  document.getElementById('src-frame').value=editable?'frame-only':src;
  const frameName=document.getElementById('src-frame-name');
  frameName.textContent=(src==='device_photos'?frameName.dataset.devicePhotos:src)+' (set on the frame)';
  document.querySelectorAll('input[name=src]').forEach(r=>{
    r.checked=r.value===src;
    r.closest('.src-opt').classList.toggle('active',r.value===src);
  });
  showSrcFields(src);
  document.getElementById('album-list').textContent='';
  const albums=c.icloud_album.albums;
  if(albums.length) albums.forEach(addAlbum); else addAlbum();
  set('nc-url',c.nextcloud_url||'');
  applyFolders(c.nextcloud_folders,c.nextcloud_known_folders);

  // Slideshow
  setSlide(c.slide_duration_seconds??300);
  setTransition(c.transition_duration_ms??2000);
  setCheck('blur-borders', c.blur_borders??true);

  // Clock
  const clk=c.show_clock??false;
  setCheck('show-clock',clk);
  document.getElementById('clock-detail').style.display=clk?'':'none';
  sel('clock-size', c.clock_size||'medium');
  sel('clock-pos',  c.clock_position||'bottomRight');

  // Photo info
  const inf=c.show_photo_info??false;
  setCheck('show-info',inf);
  document.getElementById('info-detail').style.display=inf?'':'none';
  sel('info-size', c.photo_info_size||'medium');
  sel('info-pos',  c.photo_info_position||'bottomRight');
  setCheck('script-font', c.use_script_font??false);
  setCheck('geocoding',   c.geocoding_enabled??false);

  // Schedule
  const sched=c.schedule_enabled??false;
  setCheck('schedule-on',sched);
  document.getElementById('sched-detail').style.display=sched?'':'none';
  set('day-start',   fmtTime(c.day_start_hour??8,   c.day_start_minute??0));
  set('night-start', fmtTime(c.night_start_hour??22, c.night_start_minute??0));
  const hasFriSat=c.fri_sat_night_start_hour!=null;
  setCheck('fri-sat-on',hasFriSat);
  document.getElementById('fri-sat-detail').style.display=hasFriSat?'':'none';
  if(hasFriSat) set('fri-sat-start',fmtTime(c.fri_sat_night_start_hour,c.fri_sat_night_start_minute??0));

  // Screen
  sel('orientation', c.screen_orientation||'auto');
  setCheck('native-off', c.use_native_screen_off??false);

  // Sync
  const si=c.sync_interval_minutes??15;
  setRange('sync-int',si); syncLbl(si);
  const st=c.sync_timeout_seconds??60;
  setRange('sync-timeout',st); syncTimeoutLbl(st);
  setCheck('del-orphans', c.delete_orphaned_files??false);

  // Android
  setCheck('autostart',    c.autostart_on_boot??false);
  setCheck('keep-alive',   c.keep_alive_enabled??false);
  set('web-ui-password','');
  document.getElementById('web-ui-password').placeholder=c.web_ui_password_set?'(password set)':'(no password)';
  setCheck('remove-password',false);
  document.getElementById('remove-password-row').style.display=c.web_ui_password_set?'':'none';
  setCheck('wifi-adb',         c.wifi_adb_enabled??true);
  setCheck('auto-update',      c.auto_update_enabled??false);

  applyLimits(c.limits);
}

/* ---- settings that need the frame ---- */
const LIMITED={wifi_adb_enabled:'wifi-adb',use_native_screen_off:'native-off',
  keep_alive_enabled:'keep-alive',nextcloud_url:'nc-url'};
function applyLimits(limits){
  document.querySelectorAll('.note').forEach(note=>note.remove());
  for(const [key,id] of Object.entries(LIMITED)){
    const input=document.getElementById(id), limit=limits[key];
    // A setting that lacks a permission can still be turned off.
    input.disabled=!!limit&&(limit.read_only||!input.checked);
    if(!limit) continue;
    const note=document.createElement('small');
    note.className='note'; note.id=id+'-note'; note.textContent=limit.reason;
    input.setAttribute('aria-describedby',note.id);
    if(input.type==='checkbox') input.previousElementSibling.append(note);
    else input.after(note);
  }
}

/* ---- WebDAV folders ---- */
function applyFolders(folders,known){
  document.querySelectorAll('input[name=nc-mode]').forEach(r=>{
    r.checked=(r.value==='all')===folders.all;
    r.disabled=!known.length&&r.value!=='all';
  });
  document.getElementById('nc-folder-list').replaceChildren(...known.map(folder=>{
    const label=document.createElement('label'), box=document.createElement('input');
    box.type='checkbox'; box.value=folder.path; box.checked=folders.selected.includes(folder.path);
    const count=folder.count==null?'':' ('+folder.count+')';
    label.append(box,(folder.path||'Share root')+count);
    return label;
  }));
  document.getElementById('nc-folder-note').textContent=known.length
    ?'This list is from the last time the frame loaded the folders.'
    :'To choose folders, load the folder list on the frame.';
  showFolders();
}
function showFolders(){
  const selected=document.querySelector('input[name=nc-mode]:checked');
  document.getElementById('nc-folder-list').style.display=selected&&selected.value==='selected'?'':'none';
  // The folders belong to the saved URL.
  document.getElementById('nc-folders').style.display=
    cfg&&document.getElementById('nc-url').value.trim()===cfg.nextcloud_url?'':'none';
}
document.querySelectorAll('input[name=nc-mode]').forEach(r=>r.addEventListener('change',showFolders));
document.getElementById('nc-url').addEventListener('input',showFolders);


function applyStatus(s){
  document.getElementById('s-count').textContent=s.photo_count??'?';
  document.getElementById('s-last').textContent=s.last_sync_iso?new Date(s.last_sync_iso).toLocaleString():'never';
  document.getElementById('s-syncing').style.display=s.is_syncing?'':'none';
  document.getElementById('s-error').textContent=
    !s.is_syncing&&s.last_sync_result==='error'?'The last sync failed':'';
}

/* ---- source fields ---- */
function showSrcFields(src){
  document.getElementById('sf-icloud').classList.toggle('show',src==='icloud_album');
  document.getElementById('sf-nc').classList.toggle('show',src==='nextcloud_link');
  document.getElementById('sf-sync').classList.toggle('show',['icloud_album','nextcloud_link'].includes(src));
}
document.querySelectorAll('input[name=src]').forEach(r=>r.addEventListener('change',()=>{
  document.querySelectorAll('.src-opt').forEach(o=>o.classList.remove('active'));
  r.closest('.src-opt').classList.add('active');
  showSrcFields(r.value);
}));

/* ---- toggles that show sub-sections ---- */
document.getElementById('show-clock').addEventListener('change',e=>{
  document.getElementById('clock-detail').style.display=e.target.checked?'':'none';
});
document.getElementById('show-info').addEventListener('change',e=>{
  document.getElementById('info-detail').style.display=e.target.checked?'':'none';
});
document.getElementById('schedule-on').addEventListener('change',e=>{
  document.getElementById('sched-detail').style.display=e.target.checked?'':'none';
});
document.getElementById('fri-sat-on').addEventListener('change',e=>{
  document.getElementById('fri-sat-detail').style.display=e.target.checked?'':'none';
});

/* ---- range labels ---- */
function durLbl(v){const s=+v;document.getElementById('dur-lbl').textContent=s<60?s+'s':(s/60|0)+'m'+(s%60?(s%60)+'s':'');}
// The number boxes hold the values to save. The sliders follow them.
function setSlide(seconds){
  set('slide-sec',seconds); setRange('slide-dur',seconds); durLbl(seconds);
}
function setTransition(ms){
  set('trans-sec',(ms/1000).toFixed(1)); setRange('trans-dur',ms);
}
function syncLbl(v){const m=+v;document.getElementById('sync-lbl').textContent=m?m+'m':'off';}
function syncTimeoutLbl(v){document.getElementById('sync-timeout-lbl').textContent=v+'s';}
document.getElementById('slide-dur').addEventListener('input',e=>setSlide(+e.target.value));
document.getElementById('trans-dur').addEventListener('input',e=>setTransition(+e.target.value));
document.getElementById('slide-sec').addEventListener('input',e=>{
  setRange('slide-dur',e.target.value||0); durLbl(e.target.value||0);
});
document.getElementById('trans-sec').addEventListener('input',e=>setRange('trans-dur',e.target.value*1000));
document.getElementById('sync-int').addEventListener('input',e=>syncLbl(e.target.value));
document.getElementById('sync-timeout').addEventListener('input',e=>syncTimeoutLbl(e.target.value));

/* ---- save ---- */
// Reads the form. Only values that differ from the baseline are sent.
function collect(){
  function time(id){
    const match=/^(\d{1,2}):(\d{2})$/.exec(document.getElementById(id).value.trim());
    return match?{h:+match[1],m:+match[2]}:{h:'invalid',m:'invalid'};
  }
  const src=document.querySelector('input[name=src]:checked');
  const day=time('day-start'), night=time('night-start');
  const friSat=document.getElementById('fri-sat-on').checked?time('fri-sat-start'):{h:null,m:null};
  const albums=Array.from(document.querySelectorAll('#album-list .album-row'),row=>{
    const [url,description,enabled]=row.querySelectorAll('input');
    return {url:url.value.trim(),description:description.value.trim(),enabled:enabled.checked};
  }).filter(album=>album.url);
  const p={
    active_source:src?src.value:cfg.active_source,
    icloud_album:{albums},
    nextcloud_url:document.getElementById('nc-url').value.trim(),
    nextcloud_folders:document.getElementById('nc-folders').style.display==='none'?cfg.nextcloud_folders:{
      all:document.querySelector('input[name=nc-mode][value=all]').checked,
      selected:Array.from(document.querySelectorAll('#nc-folder-list input:checked'),box=>box.value),
    },
    slide_duration_seconds:+document.getElementById('slide-sec').value,
    transition_duration_ms:Math.round(document.getElementById('trans-sec').value*1000),
    blur_borders:document.getElementById('blur-borders').checked,
    sync_interval_minutes:+document.getElementById('sync-int').value,
    sync_timeout_seconds:+document.getElementById('sync-timeout').value,
    delete_orphaned_files:document.getElementById('del-orphans').checked,
    show_clock:document.getElementById('show-clock').checked,
    clock_size:document.getElementById('clock-size').value,
    clock_position:document.getElementById('clock-pos').value,
    show_photo_info:document.getElementById('show-info').checked,
    photo_info_size:document.getElementById('info-size').value,
    photo_info_position:document.getElementById('info-pos').value,
    use_script_font:document.getElementById('script-font').checked,
    geocoding_enabled:document.getElementById('geocoding').checked,
    schedule_enabled:document.getElementById('schedule-on').checked,
    day_start_hour:day.h,
    day_start_minute:day.m,
    night_start_hour:night.h,
    night_start_minute:night.m,
    fri_sat_night_start_hour:friSat.h,
    fri_sat_night_start_minute:friSat.m,
    screen_orientation:document.getElementById('orientation').value,
    use_native_screen_off:document.getElementById('native-off').checked,
    autostart_on_boot:document.getElementById('autostart').checked,
    keep_alive_enabled:document.getElementById('keep-alive').checked,
    wifi_adb_enabled:document.getElementById('wifi-adb').checked,
    auto_update_enabled:document.getElementById('auto-update').checked,
  };
  const password=document.getElementById('web-ui-password').value;
  if(document.getElementById('remove-password').checked) p.web_ui_password='';
  else if(password) p.web_ui_password=password;
  return p;
}

function changedSettings(){
  const now=collect();
  return Object.fromEntries(Object.entries(now).filter(([key,value])=>
    JSON.stringify(value)!==JSON.stringify(baseline[key])));
}

const settingNames=keys=>keys.map(key=>key.replace(/_/g,' ')).join(', ');

// Sends the edits with adapter.save or adapter.sync. Returns the result, or
// null if nothing was saved.
async function submit(send){
  if(!baseline){toast('Settings have not loaded. Reload this page.','err');return null;}
  document.body.inert=true;  // no edits between sending and reloading the form
  try{
    const changes=changedSettings();
    let revision=cfg.revision;
    for(;;){
      const result=await send({revision,changes});
      if(result.conflicts){
        if(!confirm('Changed elsewhere since you opened this page: '+settingNames(result.conflicts)+
          '.\n\nReplace those changes with yours?')){
          toast('Nothing was saved. Your edits are still in the form.','err');
          return null;
        }
        revision=result.revision;
        continue;
      }
      if(Object.keys(changes).length&&!await load())
        result.warnings=[...result.warnings,'Could not show the saved settings. Reload this page'];
      return result;
    }
  }catch(e){
    const fields=Object.entries(e.fields||{}).map(([key,message])=>settingNames([key])+': '+message);
    toast(['Save failed: '+e.message,...fields].join('. '),'err');
    return null;
  }finally{
    document.body.inert=false;
  }
}

async function saveSettings(){
  const result=await submit(adapter.save);
  if(!result) return;
  // Saving a changed photo source also requests a sync.
  const sync=result.sync?[syncMessages[result.sync]]:[];
  toast(['Settings saved',...sync,...result.warnings].join('. '),result.warnings.length?'err':'ok');
  if(result.sync) setTimeout(loadStatus,2000);
}

const syncMessages={
  started:'Sync started',
  joined:'A sync is already running',
  queued:'A sync with the new settings starts after the current one',
  skipped:'This photo source does not sync',
};

async function syncNow(){
  const result=await submit(adapter.sync);
  if(!result) return;
  toast([syncMessages[result.sync],...result.warnings].join('. '),result.warnings.length?'err':'ok');
  setTimeout(loadStatus,2000);
}

/* ---- updates ---- */
const checkButton=document.getElementById('check-update');
const installButton=document.getElementById('install-update');
let updateVersion=null;   // the version that Install installs
let updateRun=0;          // a newer check or install stops the older one's messages

function showUpdate(text,version=null,busy=false){
  document.getElementById('update-status').textContent=text;
  updateVersion=version;
  installButton.textContent='Install '+version;
  installButton.style.display=version?'':'none';
  checkButton.disabled=installButton.disabled=busy;
}

function showUpdateResult(result){
  const messages={
    available:`Version ${result.version} is available.`,
    current:"You're up to date.",
    busy:'An update check or install is already in progress.',
    unsupported:'Updates are only available on Android.',
    unavailable:'No installable update was found.',
    failed:'Could not check for updates. Try again.',
  };
  showUpdate(messages[result.status]||messages.failed,result.version);
}

async function checkForUpdates(){
  updateRun++;
  showUpdate('Checking for updates…',null,true);
  try{
    showUpdateResult(await adapter.checkForUpdate());
  }catch(e){
    showUpdateResult({status:'failed'});
  }
}

async function installUpdate(){
  const run=++updateRun;
  const version=updateVersion;
  showUpdate('Starting the update…',null,true);
  let result;
  try{
    result=await adapter.installUpdate(version);
  }catch(e){
    showUpdate('Could not start the update: '+e.message,version);
    return;
  }
  if(result.status!=='installing'){showUpdateResult(result);return;}

  let quietSince=null;   // when the download and install stopped being reported
  while(run===updateRun){
    let status=null;
    try{status=await adapter.updateStatus();}catch(e){}
    if(run!==updateRun) return;
    if(!status){
      quietSince??=Date.now();
      showUpdate('Waiting for the frame to restart…',null,true);
    }else if(status.installed_version===version){
      showUpdate(`Version ${version} is installed. Reload this page.`);
      return;
    }else if(status.failed){
      showUpdate(`Could not install version ${version}. Try again.`,version);
      return;
    }else if(status.installing){
      quietSince=null;
      showUpdate(status.progress==null?'Installing…':
        `Downloading… ${Math.round(status.progress*100)}%`,null,true);
    }else if(result.needs_confirmation){
      // Someone may decline on the frame, so Install stays available.
      showUpdate('Confirm the install on the frame.',version);
    }else{
      quietSince??=Date.now();
      showUpdate('Installing…',null,true);
    }
    if(!result.needs_confirmation&&quietSince&&Date.now()-quietSince>UPDATE_TIMEOUT){
      showUpdate(`Version ${version} did not install in time. Check the frame, then try again.`,version);
      return;
    }
    await new Promise(resolve=>setTimeout(resolve,UPDATE_POLL));
  }
}
const UPDATE_POLL=2000;
const UPDATE_TIMEOUT=5*60*1000;

/* ---- helpers ---- */
function set(id,v){document.getElementById(id).value=v;}
function sel(id,v){const el=document.getElementById(id);if(el)el.value=v;}
function setCheck(id,v){const el=document.getElementById(id);if(el)el.checked=!!v;}
function setRange(id,v){const el=document.getElementById(id);if(el)el.value=v;}
function fmtTime(h,m){return String(h).padStart(2,'0')+':'+String(m).padStart(2,'0');}
function toast(msg,type){
  const t=document.getElementById('toast');
  t.textContent=msg;t.className=type;t.style.display='block';
  clearTimeout(toast.timer);
  toast.timer=setTimeout(()=>t.style.display='none',type==='err'?8000:3000);
}

async function loadStatus(){
  const error=document.getElementById('s-error');
  try{
    applyStatus(await adapter.status());
  }catch(e){
    error.textContent='The frame is not responding';
  }
}

document.querySelectorAll('button.save').forEach(b=>b.addEventListener('click',saveSettings));
document.getElementById('sync-now').addEventListener('click',syncNow);
checkButton.addEventListener('click',checkForUpdates);
installButton.addEventListener('click',installUpdate);
document.getElementById('add-album').addEventListener('click',()=>addAlbum().focus());

load();loadStatus();
setInterval(loadStatus,10000);   // refresh status bar only — don't reset the form
