'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const time = require('../infra/time');
const features = require('../infra/features');
const { parseBoolean } = require('../infra/configValues');
const { sendDenial } = require('../core/wechatSendPolicy');

const instances = new WeakMap();
function settings(config) {
  const raw = config.groupIdle || {};
  const integer = (value, fallback, min, max) => Number.isFinite(Number(value))
    ? Math.max(min, Math.min(max, Math.floor(Number(value)))) : fallback;
  return {
    enabled: parseBoolean(raw.enabled) === true && !features.isDisabled(config, 'groupIdle') && !features.isDisabled(config, 'proactiveCare') && !features.isDisabled(config, 'careGroups'),
    groups: Array.isArray(raw.groups) ? [...new Set(raw.groups.filter(x => typeof x === 'string' && /^[^\s]{1,110}@chatroom$/.test(x)))].slice(0,20) : [],
    silenceMinutes: integer(raw.silenceMinutes,60,5,1440),
    cooldownMinutes: integer(raw.cooldownMinutes,120,5,1440),
    maxPerDay: integer(raw.maxPerDay,2,1,20),
    windows: time.parseWindows(raw.windows?.length ? raw.windows : ['09:00-23:00']),
  };
}
function observation(value, now) {
  if (!value || typeof value !== 'object') return null;
  const { chat, latestId } = value;
  const lastMessageAt = Number(value.lastMessageAt), lastHumanAt = Number(value.lastHumanAt), observedAt = Number(value.observedAt);
  if (typeof chat !== 'string' || !chat.endsWith('@chatroom') || typeof latestId !== 'string' || !latestId || latestId.length>200) return null;
  if (![lastMessageAt,lastHumanAt,observedAt].every(Number.isFinite) || lastHumanAt<=0 || lastHumanAt>lastMessageAt || lastMessageAt>now+5000 || observedAt>now+5000 || now-observedAt>90000) return null;
  return {chat,latestId,lastMessageAt,lastHumanAt,observedAt};
}

class GroupIdle {
  constructor(runtime, {clock=Date.now}={}) {
    this.runtime=runtime;this.clock=clock;this.tickets=new Map();this.state={};this.broken=false;
    this.file=runtime.config.paths?.dataDir ? path.join(runtime.config.paths.dataDir,'group-idle-state.json') : '';
    if(this.file) {
      try {
        const state=JSON.parse(fs.readFileSync(this.file,'utf8'));
        if(!state || typeof state!=='object' || Array.isArray(state)) throw Error('invalid idle state');
        for (const value of Object.values(state)) {
          if (!value || typeof value !== 'object' || !Number.isFinite(value.handledHumanAt) || !Number.isFinite(value.attemptedAt) || !Number.isInteger(value.count) || value.count < 0 || typeof value.day !== 'string') throw Error('invalid idle entry');
        }
        this.state=state;
      } catch(err) { if(err.code!=='ENOENT') this.broken=true; }
    }
  }
  allowed(snapshot,now=this.clock()) {
    const config=this.runtime.config, cfg=settings(config);
    if(this.broken || !cfg.enabled || !cfg.groups.includes(snapshot.chat)) return false;
    const contact=this.runtime.contacts?.get(snapshot.chat);
    if(sendDenial(config,{chatId:snapshot.chat,isGroup:true,names:[contact?.name,contact?.remark]},this.runtime.contacts||null)) return false;
    const state=this.state[snapshot.chat] || {};
    if(now-snapshot.lastMessageAt < cfg.silenceMinutes*60000) return false;
    if(Number(state.handledHumanAt)>=snapshot.lastHumanAt) return false;
    if(Number(state.attemptedAt) && now-Number(state.attemptedAt)<cfg.cooldownMinutes*60000) return false;
    const tz=time.resolveTimeZone(config);
    if(!time.inWindows(time.minutesOfDay(now,tz),cfg.windows)) return false;
    if(state.day===time.dayKey(now,tz) && Number(state.count)>=cfg.maxPerDay) return false;
    return true;
  }
  prepare(observations) {
    const now=this.clock();
    for(const [id,ticket] of this.tickets) if(ticket.expiresAt<=now) this.tickets.delete(id);
    const pending=new Set([...this.tickets.values()].map(x=>x.snapshot.chat));
    for(const value of (Array.isArray(observations)?observations:[]).slice(0,20)) {
      const snapshot=observation(value,now);
      if(!snapshot || pending.has(snapshot.chat) || !this.allowed(snapshot,now)) continue;
      const id=randomUUID();
      const ticket={id,snapshot,expiresAt:now+120000};
      this.tickets.set(id,ticket);
      const contact=this.runtime.contacts?.get(snapshot.chat);
      return {due:true,ticket:id,target:{wxid:snapshot.chat,name:contact?.label||contact?.name||snapshot.chat,isGroup:true}};
    }
    return {due:false,reason:this.broken?'state_unavailable':'no_idle_group'};
  }
  cancel(id) {this.tickets.delete(id);}
  claim(id,value) {
    const now=this.clock(), ticket=this.tickets.get(id), current=observation(value,now);
    this.tickets.delete(id);
    if(!ticket || ticket.expiresAt<=now || !current) return false;
    const before=ticket.snapshot;
    if(current.chat!==before.chat || current.latestId!==before.latestId || current.lastMessageAt!==before.lastMessageAt || current.lastHumanAt!==before.lastHumanAt || !this.allowed(current,now)) return false;
    const old=this.state[current.chat]||{}, day=time.dayKey(now,time.resolveTimeZone(this.runtime.config));
    const next={...this.state,[current.chat]:{handledHumanAt:current.lastHumanAt,attemptedAt:now,day,count:(old.day===day?Number(old.count)||0:0)+1}};
    // Consume before an external send. Lost responses or ambiguous delivery must
    // not cause an automatic second message into the same quiet period.
    if(this.file) {
      fs.mkdirSync(path.dirname(this.file),{recursive:true});
      const tmp=this.file+'.tmp';
      fs.writeFileSync(tmp,JSON.stringify(next));
      fs.renameSync(tmp,this.file);
    }
    this.state=next;
    return true;
  }
}
function forRuntime(runtime) {
  if(!instances.has(runtime)) instances.set(runtime,new GroupIdle(runtime));
  return instances.get(runtime);
}
module.exports={GroupIdle,forRuntime,settings,observation};
