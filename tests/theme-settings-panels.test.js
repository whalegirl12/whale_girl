 'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
async function main(){for(const name of ['html-full-theme','html-light-theme']){
 const source=fs.readFileSync(path.join(__dirname,'../launcher_flutter/examples',name,'ui/app.js'),'utf8');
 const nodes=new Map();const node=id=>{if(!nodes.has(id)){let value='';nodes.set(id,{get value(){return value;},set value(v){value=String(v);},checked:false,disabled:true,textContent:'',addEventListener(event,callback){this[event]=callback;}});}return nodes.get(id);};
 let writes=0,deny=false;const save=async()=>{if(deny)throw {code:'PERMISSION_DENIED'};writes++;};
 const context=vm.createContext({document:{querySelector:selector=>node(selector.slice(1))},whale:{
 voice:{getSettings:async()=>({supported:true,provider:'volcengine',enabled:false,probability:25,timeout:85,speed:1}),update:save},
 moments:{getSettings:async()=>({featureEnabled:false,enabled:false,withImage:true,interval:6,maxPerDay:1}),update:save},
 persona:{get:async()=>({name:'鲸鲸',job:'',personality:'',sourcePreset:'one'}),update:async(patch,source)=>{assert.equal(source,'one');return save();}},
 reminders:{getSettings:async()=>({enabled:true,maxPerDay:0,quietAfterMinutes:30}),updateSettings:save}}});
 const start=source.indexOf('function setupThemeSettingsPanels()');const end=source.indexOf('const refreshThemeSettingsPanels');
 vm.runInContext(source.slice(start,end)+'globalThis.refresh=setupThemeSettingsPanels();',context);
 assert.equal(writes,0);await context.refresh();assert.equal(writes,0);
 for(const key of ['voice','moments','persona','rules']){
  const button=node('save-'+key);assert.equal(button.disabled,false);
  deny=true;await button.click({currentTarget:button});assert.match(node(key+'-result').textContent,/PERMISSION_DENIED/);assert.equal(button.disabled,false);
  deny=false;await button.click({currentTarget:button});assert.equal(node(key+'-result').textContent,'设置已保存。');
 }
 assert.equal(writes,4);node('voice-timeout').value='unfinished';await node('save-voice').click({currentTarget:node('save-voice')});assert.equal(writes,4);assert.equal(node('voice-timeout').value,'unfinished');
 }
 console.log('Theme settings panel tests passed');}
main().catch(e=>{console.error(e);process.exitCode=1;});
