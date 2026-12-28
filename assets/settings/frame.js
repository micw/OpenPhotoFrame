'use strict';
// Connects the settings form to the app when the frame shows this page. Android
// provides `openPhotoFrame`, which only this page can use.
document.documentElement.classList.add('on-frame');

const waiting=new Map();
let lastId=0;
function call(action,data={}){
  return new Promise((resolve,reject)=>{
    const id=++lastId;
    waiting.set(id,{resolve,reject});
    openPhotoFrame.postMessage(JSON.stringify({id,action,data}));
  });
}
openPhotoFrame.onmessage=event=>{
  const message=JSON.parse(event.data);
  if(message.event==='back') return leave();
  if(message.event==='resumed') return refreshLimits().catch(()=>{});
  const reply=waiting.get(message.id);
  if(!reply) return;
  waiting.delete(message.id);
  if(!message.error) return reply.resolve(message.result);
  const error=new Error(message.error);
  error.fields=message.fields;
  reply.reject(error);
};

const adapter={
  elsewhere:'in the full settings',
  load:()=>call('load'),
  save:edits=>call('save',edits),
  sync:edits=>call('sync',edits),
  status:()=>call('status'),
  checkForUpdate:()=>call('check_update'),
  confirm:message=>call('confirm',{message}),
  allow:setting=>call('allow',{setting}),
  ready:()=>call('ready'),
};

// Runs for the Back button and the full settings button.
async function leave(){
  const unsaved=!!baseline&&Object.keys(changedSettings()).length>0;
  const choice=await call('close',{unsaved});
  if(choice==='save'&&await submit(adapter.save)) await call('close',{unsaved:false});
}
document.getElementById('full-settings').addEventListener('click',()=>leave());
