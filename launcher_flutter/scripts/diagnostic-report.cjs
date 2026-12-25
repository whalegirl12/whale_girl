"use strict";
const fs = require('node:fs');
const path = require('node:path');
const {registerSecrets, redactSecrets} = require('../../src/infra/redact');
const LOGS = ['launcher.log','bridge.log','kernel.log','whale.log','crash.log','bridge-crash.log','bridge-hang.log','bridge-boot.log','uia-fault.log','uia-selftest.log','wechat-bridge-4x.log'];
const privateField = /^(ownerName|userName|aliases|names|wxids|ownerContacts|wechatId|ignoreSenders|whitelist|mutedGroups|testChat|chatTitle|account|accountNick|accountWhy|dbDir|location|city|dataDir|configFile)$/i;
function mask(value) {
  if (Array.isArray(value)) return value.map(mask);
  if (!value || typeof value !== 'object') return typeof value === 'string' ? text(value) : value;
  return Object.fromEntries(Object.entries(value).map(([key,v]) => [key,
    /api.?key|token|secret|password|authorization|cookie|session|^spell$/i.test(key) || privateField.test(key) ? '***' : mask(v)]));
}
function text(value) {
  return redactSecrets(value).replace(/\bwxid_[A-Za-z0-9_-]{4,}/g,'wxid_***')
    .replace(/\b1[3-9]\d{9}\b/g,'1**********').replace(/\b\d{9,}@chatroom\b/g,'***@chatroom')
    .replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g,'***@***')
    .replace(/([A-Za-z]:\\Users\\)[^\\\s"']+/gi,'$1***');
}
function collect(root, input = {}) {
  const data = path.join(root,'data');
  const readJson = file => { try { return JSON.parse(fs.readFileSync(file,'utf8')); } catch { return null; } };
  const config = readJson(path.join(root,'config.json')) || readJson(path.join(data,'config.json'));
  const settings = readJson(path.join(data,'settings.json'));
  registerSecrets(config); registerSecrets(settings); registerSecrets(process.env);
  const files = {'info.txt': 'Flutter 启动器诊断包\n' + new Date().toISOString() + '\n原文：' + (input.includeRaw === true ? '已明确选择' : '不包含')};
  if (input.status && typeof input.status === 'object') {
    files['status-redacted.json'] = JSON.stringify(mask(input.status), null, 2);
  }
  if (typeof input.doctor === 'string') files['doctor.txt'] = text(input.doctor);
  files['report.json'] = JSON.stringify(mask({
    schemaVersion: 1,
    capturedAt: new Date().toISOString(),
    platform: process.platform,
    node: process.version,
    includeRaw: input.includeRaw === true,
    statusAvailable: Boolean(input.status),
    doctorIncluded: typeof input.doctor === 'string',
  }), null, 2);
  if (config) files['config-redacted.json'] = JSON.stringify(mask(config),null,2);
  if (settings) files['settings-redacted.json'] = JSON.stringify(mask(settings),null,2);
  files['logs/launcher-session.log'] = text(input.logs || '');
  function add(file, destination, limit) {
    try {
      if (!fs.lstatSync(file).isFile()) return;
      const fd = fs.openSync(file,'r');
      try {
        const length = fs.fstatSync(fd).size;
        const bytes = Buffer.alloc(Math.min(length,limit));
        fs.readSync(fd,bytes,0,bytes.length,Math.max(0,length-bytes.length));
        files[destination] = text(bytes.toString('utf8'));
      } finally { fs.closeSync(fd); }
    } catch { /* Missing files are normal on a clean installation. */ }
  }
  for (const name of LOGS) for (const suffix of ['', '.1']) add(path.join(data,name+suffix),'logs/current/'+name+suffix,2*1024*1024);
  const archive = path.join(data,'logs');
  if (fs.existsSync(archive)) {
    const runs = fs.readdirSync(archive,{withFileTypes:true}).filter(e=>e.isDirectory()&&!e.isSymbolicLink()&&e.name.startsWith('run-'))
      .map(e=>({name:e.name,time:fs.statSync(path.join(archive,e.name)).mtimeMs})).sort((a,b)=>b.time-a.time).slice(0,2);
    for (const run of runs) for (const name of LOGS) add(path.join(archive,run.name,name),'logs/'+run.name+'/'+name,1024*1024);
  }
  if (input.includeRaw === true) {
    const raw = path.join(data,'trace','raw');
    if (fs.existsSync(raw)) {
      const recent = fs.readdirSync(raw,{withFileTypes:true}).filter(e=>e.isFile()&&!e.isSymbolicLink()&&e.name.endsWith('.json'))
        .map(e=>({name:e.name,time:fs.statSync(path.join(raw,e.name)).mtimeMs})).filter(e=>Date.now()-e.time<=30*60*1000)
        .sort((a,b)=>b.time-a.time).slice(0,60);
      for (const item of recent) add(path.join(raw,item.name),'trace/raw/'+item.name,1024*1024);
    }
  }
  return {ok:true, files};
}
module.exports = {collect};
if(require.main===module) (async()=>{
  const chunks=[];for await(const chunk of process.stdin)chunks.push(chunk);
  const input=JSON.parse(Buffer.concat(chunks).toString('utf8')||'{}');
  process.stdout.write(JSON.stringify(collect(process.cwd(),input)));
})().catch(()=>{process.stderr.write('诊断资料收集失败');process.exitCode=1;});
