'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const gate=()=>{let resolve;const promise=new Promise(r=>{resolve=r;});return {promise,resolve};};
async function main(){for(const name of ['html-full-theme','html-light-theme']){
 const source=fs.readFileSync(path.join(__dirname,'../launcher_flutter/examples',name,'ui/app.js'),'utf8');
 const nodes=new Map();function node(id){if(!nodes.has(id))nodes.set(id,{value:'',checked:false,disabled:false,textContent:'',addEventListener(event,cb){this[event]=cb;}});return nodes.get(id);}
 const pending=[];let saveGate=null;
 const context=vm.createContext({document:{querySelector:s=>node(s.slice(1))},whale:{
 voice:{getSettings:async()=>({supported:false}),update:async()=>{}},
 moments:{getSettings:async()=>({interval:6,maxPerDay:1}),update:async()=>{}},
 reminders:{getSettings:async()=>({maxPerDay:1,quietAfterMinutes:30}),updateSettings:async()=>{}},
 persona:{get:()=>pending.length?pending.shift().promise:Promise.resolve({name:'初始',job:'',personality:'',sourcePreset:'one'}),update:async()=>{if(saveGate)await saveGate.promise;}}
 }});
 vm.runInContext(source.slice(source.indexOf('function setupThemeSettingsPanels()'),source.indexOf('const refreshThemeSettingsPanels'))+'globalThis.refresh=setupThemeSettingsPanels();',context);
 await context.refresh();
 const older=gate(),newer=gate();pending.push(older,newer);
 const first=node('reload-persona').click(),second=node('reload-persona').click();
 newer.resolve({name:'新响应',job:'',personality:'',sourcePreset:'one'});await second;
 older.resolve({name:'旧响应',job:'',personality:'',sourcePreset:'one'});await first;
 assert.equal(node('persona-name').value,'新响应','older response must not overwrite newer');
 const editing=gate();pending.push(editing);const refreshing=node('reload-persona').click();
 node('persona-name').value='用户编辑';node('persona-name').input();
 editing.resolve({name:'服务器',job:'',personality:'',sourcePreset:'one'});await refreshing;
 assert.equal(node('persona-name').value,'用户编辑','read must preserve edits made in flight');
 saveGate=gate();const save=node('save-persona').click({currentTarget:node('save-persona')});
 assert.equal(node('reload-persona').disabled,true);
 await node('reload-persona').click();
 saveGate.resolve();await save;
 assert.equal(node('reload-persona').disabled,false);
 assert.equal(node('save-voice').disabled,true,'unsupported platform remains disabled');
 node('persona-name').value='未保存编辑';node('persona-name').input();
 const changed=gate();pending.push(changed);const switching=node('reload-persona').click();
 changed.resolve({name:'另一人设',job:'',personality:'',sourcePreset:'two'});await switching;
 assert.equal(node('persona-name').value,'未保存编辑');
 assert.match(node('persona-result').textContent,/PERSONA_CONFLICT/);
 }console.log('Theme settings refresh race tests passed');}
main().catch(error=>{console.error(error);process.exitCode=1;});
