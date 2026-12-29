'use strict';
// Connects the settings form to the frame over HTTP, and runs the tools that
// only the browser has: photo uploads and the app log.

async function request(path,options){
  const response=await fetch(path,options);
  const body=await response.json().catch(()=>null);
  if(response.ok&&body) return body;
  if(response.status===409&&body&&body.conflicts) return body;
  const error=new Error((body&&body.error)||'HTTP '+response.status);
  error.fields=body&&body.fields;
  throw error;
}
const post=(path,data)=>request(path,{method:'POST',
  headers:{'Content-Type':'application/json'},body:JSON.stringify(data)});

const adapter={
  load:()=>request('/api/config'),
  save:edits=>post('/api/config',edits),
  sync:edits=>post('/api/sync',edits),
  status:()=>request('/api/status'),
  checkForUpdate:()=>request('/api/update/check',{method:'POST'}),
  installUpdate:version=>post('/api/update/install',{version}),
  // The frame does not answer while Android replaces the app.
  updateStatus:()=>request('/api/update',{signal:AbortSignal.timeout(5000)}),
};

/* ---- upload ---- */
const dz=document.getElementById('drop-zone');
const fi=document.getElementById('fi');
dz.addEventListener('click',()=>fi.click());
dz.addEventListener('dragover',e=>{e.preventDefault();dz.classList.add('over');});
dz.addEventListener('dragleave',()=>dz.classList.remove('over'));
dz.addEventListener('drop',e=>{e.preventDefault();dz.classList.remove('over');uploadFiles(e.dataTransfer.files);});
fi.addEventListener('change',()=>{uploadFiles(fi.files);fi.value='';});
async function uploadFiles(files){
  const list=document.getElementById('upload-list');
  for(const f of files){
    const el=document.createElement('div');el.className='u';el.textContent=f.name+'…';list.prepend(el);
    try{
      await request('/api/photos?filename='+encodeURIComponent(f.name),{method:'POST',body:f});
      el.className='u ok';el.textContent='✓ '+f.name;
    }catch(e){el.className='u err';el.textContent='✗ '+f.name+': '+e;}
  }
  setTimeout(loadStatus,500);
}

/* ---- log ---- */
let allLogEntries=[];
const LOG_COLORS={SEVERE:'#f55',WARNING:'#fc8',INFO:'#6af',FINE:'#777',FINER:'#555',FINEST:'#555'};
async function loadLog(){
  try{
    allLogEntries=(await request('/api/log')).entries;
    renderLog();
  }catch(e){
    const box=document.getElementById('log-box');
    box.textContent='Could not load the log: '+e.message; box.style.color='#f77';
  }
}
function renderLog(){
  const errOnly=document.getElementById('log-err-only').checked;
  const box=document.getElementById('log-box');
  const entries=errOnly?allLogEntries.filter(e=>e.l==='SEVERE'||e.l==='WARNING'):allLogEntries;
  if(!entries.length){box.textContent='(no log entries)';box.style.color='#555';return;}
  const part=(text,color)=>{
    const span=document.createElement('span');
    span.textContent=text; span.style.color=color;
    return span;
  };
  box.replaceChildren(...entries.flatMap(e=>[
    part('['+e.l.padEnd(7)+']',LOG_COLORS[e.l]||'#aaa'),
    part(' '+e.t.replace('T',' ').replace(/\.\d+Z?$/,'')+' ','#666'),
    e.m,
    ...(e.e?[part('\n  '+e.e,'#f77')]:[]),
    '\n',
  ]));
  box.style.color='';
}
function copyLog(){
  const entries=allLogEntries;
  const text=entries.map(e=>`[${e.l}] ${e.t} ${e.m}${e.e?' — '+e.e:''}`).join('\n');
  // navigator.clipboard requires HTTPS; use execCommand fallback for plain HTTP
  if(navigator.clipboard&&window.isSecureContext){
    navigator.clipboard.writeText(text).then(()=>toast('Log copied','ok'),()=>fallbackCopy(text));
  }else{
    fallbackCopy(text);
  }
}
function fallbackCopy(text){
  const ta=document.createElement('textarea');
  ta.value=text;
  ta.style.cssText='position:fixed;left:-9999px;top:-9999px;opacity:0';
  document.body.appendChild(ta);
  ta.focus();ta.select();
  try{document.execCommand('copy');toast('Log copied','ok');}
  catch(e){toast('Copy failed — select text manually','err');}
  document.body.removeChild(ta);
}

document.getElementById('log-refresh').addEventListener('click',loadLog);
document.getElementById('log-copy').addEventListener('click',copyLog);
document.getElementById('log-err-only').addEventListener('change',renderLog);
loadLog();
setInterval(loadLog,15000);
