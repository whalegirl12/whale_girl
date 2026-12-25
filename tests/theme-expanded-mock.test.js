 'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
async function main(){const operations=[];const window={dispatchEvent:event=>operations.push(event)};
vm.runInNewContext(fs.readFileSync(path.join(__dirname,'../launcher_flutter/examples/theme-dev/mock-sdk.js'),'utf8'),{window,CustomEvent:function(type,{detail}){this.type=type;this.detail=detail;}});
const sdk=window.whale;assert.equal(operations.length,0);
const providers=await sdk.voice.providers();providers[0].name='mutated';assert.notEqual((await sdk.voice.providers())[0].name,'mutated');
await assert.rejects(sdk.voice.models('unknown'),{code:'INVALID_PARAMS'});await assert.rejects(sdk.voice.voices('volcengine','unknown'),{code:'INVALID_PARAMS'});
assert.equal((await sdk.voice.models('volcengine'))[0].id,'standard');
await sdk.voice.update({model:'standard',voice:'preview-voice'});await assert.rejects(sdk.voice.update({voice:'fake'}),{code:'INVALID_PARAMS'});
const preset=await sdk.persona.presets.create('新预设','preview-default');assert.equal((await sdk.persona.get()).sourcePreset,preset.id);
await assert.rejects(sdk.persona.presets.create('另一个','preview-default'),{code:'PERSONA_CONFLICT'});
await sdk.persona.presets.rename(preset.id,'改名');assert.equal((await sdk.persona.presets.list()).find(p=>p.id===preset.id).name,'改名');
await assert.rejects(sdk.persona.presets.delete('preview-default'),{code:'PERSONA_OPERATION_FAILED'});
await sdk.persona.presets.delete(preset.id);await sdk.bridge.restart();assert.equal((await sdk.moments.list()).length,0);
await assert.rejects(sdk.moments.list({limit:null}),{code:'INVALID_PARAMS'});
assert.equal(operations.filter(e=>e.detail.method==='bridge.restart').length,1);console.log('Expanded theme mock tests passed');}
main().catch(e=>{console.error(e);process.exitCode=1;});
