/* Browser preview only. Load before your theme script, never ship in a theme ZIP. */
(() => {
  if (window.whale) return;
  const listeners = new Map(['runtime.changed', 'settings.changed', 'storage.changed', 'navigation.changed']
    .map(name => [name, new Set()]));
  let status = {running: false, ready: false, bridgeConnected: false,
    wechatConnected: false, uptimeSeconds: 0, busy: false};
  const info = {version: '4.9.0-preview', sdkVersion: '1.0.0', platform: 'windows'};
  const storage = new Map();
  const reminders = [];
  let reminderSequence = 0;
  const previewStickers = [{id: 'preview-happy', category: 'happy', label: '开心', tags: ['开心', '问候']}];
  const previewPlugins = [{id: 'preview-theme', name: '预览主题', version: '1.0.0', kind: 'theme', enabled: false}];
  const invalidBusiness = () => { throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'}); };
  const listOptions = (options, allowed) => {
    if (!options || typeof options !== 'object' || Array.isArray(options) ||
        Object.keys(options).some(key => !allowed.includes(key))) invalidBusiness();
    const limit = options.limit === undefined ? 100 : options.limit;
    if (!Number.isInteger(limit) || limit < 1 || limit > 100) invalidBusiness();
    return limit;
  };
  const invalidReminder = () => { throw Object.assign(new Error('INVALID_PARAMS'),
    {code: 'INVALID_PARAMS'}); };
  let settings = {theme: 'light', monet: false, textHalo: true,
    backdropOpacity: 0.35, surfaceOpacity: 0.82};
  const request = (method, detail) => {
    window.dispatchEvent(new CustomEvent('whale-preview:operation',
      {detail: {method, ...detail}}));
  };
  let voiceSettings = {supported: true, provider: 'volcengine', model: 'standard', voice: 'preview-voice', enabled: false, privateChats: true, groups: false, probability: 25, timeout: 85, speed: 1};
  let momentsSettings = {featureEnabled: false, enabled: false, withImage: true, interval: 6, maxPerDay: 1};
  let personaContent = {sourcePreset: 'preview-default', name: '鲸鲸', job: '', personality: '', appearance: '', background: '', customPrompt: '', age: 23, privateMaxChars: 100, groupMaxChars: 70, maxBubbles: 2, historyTurns: 200, groupHistoryTurns: 150, emojiChance: 0};
  let presets = [{id:'preview-default',name:'预览预设',source:'builtin'}];
  let presetSequence = 0;
  const copy = value => JSON.parse(JSON.stringify(value));
  const validId = value => typeof value==='string' && value.length>0 && value.length<=256 && !/[\x00-\x1f/\\]/.test(value);
  const validName = value => typeof value==='string' && value.trim().length>0 && value.length<=40 && !/[\x00-\x1f]/.test(value);
  const fail = code => {throw Object.assign(new Error(code),{code});};
  const voiceProviders = [{id:'volcengine',name:'火山引擎预览',supported:true}];
  const voiceModels = [{id:'standard',name:'标准音色'}];
  const voiceVoices = [{id:'preview-voice',name:'预览音色'}];
  let reminderSettings = {enabled: false, maxPerDay: 0, quietAfterMinutes: 30};
  const validatePatch = (patch, fields) => {
    if (!patch || typeof patch !== 'object' || Array.isArray(patch) || !Object.keys(patch).length) invalidBusiness();
    for (const [key, value] of Object.entries(patch)) {
      const rule = fields[key];
      if (!rule || !rule(value)) invalidBusiness();
    }
  };
  const bool = value => typeof value === 'boolean';
  const number = (min, max, integer = false) => value => typeof value === 'number' && Number.isFinite(value) && value >= min && value <= max && (!integer || Number.isInteger(value));
  const voiceFields = {provider:value=>voiceProviders.some(row=>row.id===value),model:value=>voiceModels.some(row=>row.id===value),voice:value=>voiceVoices.some(row=>row.id===value),enabled: bool, privateChats: bool, groups: bool, probability: number(0, 100), timeout: number(5, 90), speed: number(.5, 2)};
  const momentsFields = {enabled: bool, featureEnabled: bool, withImage: bool, interval: number(.5, 168), maxPerDay: number(0, 100, true)};
  const personaFields = {};
  for (const [key, limit] of Object.entries({name:80,job:200,personality:4000,appearance:4000,background:12000,customPrompt:24000})) personaFields[key] = value => typeof value === 'string' && value.length <= limit;
  for (const [key, min, max] of [['age',0,150],['privateMaxChars',40,800],['groupMaxChars',20,300],['maxBubbles',1,8],['historyTurns',4,400],['groupHistoryTurns',2,300],['emojiChance',0,1]]) personaFields[key] = number(min,max,key !== 'emojiChance');
  const pages = new Set(['status', 'persona', 'stickers', 'voice', 'moments',
    'reminders', 'bridge', 'diagnostics', 'plugins', 'themes', 'settings']);
  let currentPage = 'status';
  const snapshot = () => Object.freeze({...status});
  const on = (event, listener) => {
    if (!listeners.has(event) || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.get(event).add(listener);
    return () => listeners.get(event).delete(listener);
  };
  const emit = (event, detail) => {
    for (const listener of [...listeners.get(event)]) {
      try { listener(Object.freeze({...detail})); } catch (_) { /* Isolate listeners. */ }
    }
  };
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    ready: async () => ({...info}),
    app: Object.freeze({getInfo: async () => ({...info})}),
    runtime: Object.freeze({getStatus: async () => snapshot(),
      start: async () => { request('runtime.start', {}); status = {...status, running: true}; return null; },
      stop: async () => { request('runtime.stop', {}); status = {...status, running: false}; return null; },
      restart: async () => { request('runtime.restart', {}); return null; }}),
    theme: Object.freeze({ready: async () => null}),
    capabilities: Object.freeze({get: async () => ({runtimeRead: true, runtimeEvents: true,
      nativeNavigation: true, runtimeControl: true, storage: true,
      themeNavigation: true, navigationEvents: true,
      window: true, personaRead: true, personaWrite: true, settingsRead: true, settingsWrite: true,
      personaPresetsRead:true,personaPresetsWrite:true,momentsContentRead:true,bridgeControl:true,voiceRead: true, voiceWrite: true, momentsRead: true, momentsWrite: true, personaContentRead: true, personaContentWrite: true, bridgeRead: true, reminderSettingsRead: true, reminderSettingsWrite: true,
      stickersRead: true, stickersWrite: true, diagnosticsRead: true, pluginsRead: true,
      remindersRead: true, remindersWrite: true})}),
    storage: Object.freeze({get: async key => storage.get(key) ?? null,
      set: async (key, value) => { storage.set(key, value);
        emit('storage.changed', {revision: Date.now(), operation: 'set', key}); return null; },
      remove: async key => { storage.delete(key);
        emit('storage.changed', {revision: Date.now(), operation: 'remove', key}); return null; },
      clear: async () => { storage.clear();
        emit('storage.changed', {revision: Date.now(), operation: 'clear'}); return null; }}),
    settings: Object.freeze({get: async () => ({...settings}),
      update: async patch => {
        request('settings.update', {patch});
        settings = {...settings, ...patch};
        emit('settings.changed', settings);
        return {...settings};
      }}),
    persona: Object.freeze({presets:Object.freeze({list:async()=>copy(presets),
      create:async(name,expectedSourcePreset)=>{
        if(!validName(name)||typeof expectedSourcePreset!=='string'||(expectedSourcePreset&&!validId(expectedSourcePreset)))invalidBusiness();
        if(expectedSourcePreset!==personaContent.sourcePreset)fail('PERSONA_CONFLICT');
        const preset={id:`preview-user-${++presetSequence}`,name:name.trim(),source:'user'};
        request('persona.presets.create',{name,expectedSourcePreset});presets.push(preset);personaContent={...personaContent,sourcePreset:preset.id};return copy(preset);
      },rename:async(id,name)=>{
        if(!validId(id)||!validName(name))invalidBusiness();
        const row=presets.find(item=>item.id===id);if(!row||row.source!=='user')fail('PERSONA_OPERATION_FAILED');
        request('persona.presets.rename',{id,name});row.name=name.trim();return copy(row);
      },delete:async id=>{
        if(!validId(id))invalidBusiness();const row=presets.find(item=>item.id===id);
        if(!row||row.source!=='user')fail('PERSONA_OPERATION_FAILED');
        request('persona.presets.delete',{id});presets=presets.filter(item=>item.id!==id);return null;
      }}),get: async () => ({...personaContent}), update: async (patch, expectedSourcePreset) => {
      validatePatch(patch, personaFields);
      if (expectedSourcePreset !== personaContent.sourcePreset) throw Object.assign(new Error('PERSONA_CONFLICT'), {code:'PERSONA_CONFLICT'});
      request('persona.update', {patch}); personaContent = {...personaContent, ...patch}; return null;
    }, list: async () => presets.map(({id,name})=>({id,name})), select: async id => {if(!validId(id))invalidBusiness();if(!presets.some(row=>row.id===id))fail('INVALID_PARAMS');request('persona.select', {id});personaContent={...personaContent,sourcePreset:id};return null;}}),
    reminders: Object.freeze({getSettings: async () => ({...reminderSettings}), updateSettings: async patch => {
      validatePatch(patch, {enabled:bool,maxPerDay:number(0,100000,true),quietAfterMinutes:number(0,100000,true)});
      request('reminders.updateSettings', {patch}); reminderSettings = {...reminderSettings, ...patch}; return null;
    }, list: async (options = {}) => {
      const {limit = 100} = options;
      if (Object.keys(options).some(key => key !== 'limit') ||
          !Number.isInteger(limit) || limit < 1 || limit > 100) invalidReminder();
      return reminders.slice(0, limit).map(item => ({...item}));
    },
      create: async item => {
        if (!item || typeof item !== 'object' || Array.isArray(item) ||
            Object.keys(item).some(key => !['chatId', 'text', 'dueAt', 'chatType'].includes(key)) ||
            typeof item.chatId !== 'string' || !item.chatId.trim() || item.chatId.length > 120 ||
            /[\x00-\x1f]/.test(item.chatId) || typeof item.text !== 'string' ||
            !item.text.trim() || item.text.length > 200 ||
            !Number.isInteger(item.dueAt) || item.dueAt <= Date.now() || item.dueAt > 8640000000000000 ||
            ('chatType' in item && !['private', 'group'].includes(item.chatType))) invalidReminder();
        request('reminders.create', {item});
        const reminder = {id: `preview-${++reminderSequence}`, chatId: item.chatId,
          text: item.text, dueAt: item.dueAt, status: 'pending'};
        reminders.unshift(reminder);
        return {id: reminder.id, dueAt: reminder.dueAt, status: reminder.status};
      },
      cancel: async id => {
        if (typeof id !== 'string' || !id || id.length > 80 || /[\x00-\x1f]/.test(id)) invalidReminder();
        request('reminders.cancel', {id});
        const index = reminders.findIndex(item => item.id === id);
        if (index < 0) throw Object.assign(new Error('REMINDERS_OPERATION_FAILED'),
          {code: 'REMINDERS_OPERATION_FAILED'});
        reminders.splice(index, 1);
        return null;
      }}),
    voice: Object.freeze({providers:async()=>copy(voiceProviders),models:async provider=>{if(!voiceProviders.some(row=>row.id===provider))invalidBusiness();return copy(voiceModels);},voices:async(provider,model)=>{if(!voiceProviders.some(row=>row.id===provider)||!voiceModels.some(row=>row.id===model))invalidBusiness();return copy(voiceVoices);},getStatus: async () => ({supported:true,enabled:voiceSettings.enabled,provider:voiceSettings.provider,hasError:false}),getSettings: async () => ({...voiceSettings}),update: async patch => {validatePatch(patch,voiceFields);request('voice.update',{patch}); voiceSettings={...voiceSettings,...patch};return {...voiceSettings};}}),
    moments: Object.freeze({list:async(options={})=>{listOptions(options,['limit']);return [];},getSettings: async () => ({...momentsSettings}),update: async patch => {validatePatch(patch,momentsFields);if(patch.enabled === true && patch.featureEnabled !== true) invalidBusiness();request('moments.update',{patch}); momentsSettings={...momentsSettings,...patch};return {...momentsSettings};}}),
    bridge: Object.freeze({restart:async()=>{request('bridge.restart',{});return null;},getStatus: async () => ({connected:status.bridgeConnected,wechatConnected:status.wechatConnected,uiaReady:false,listenerReady:false,lastSeenSeconds:-1,accountIssue:false})}),
    stickers: Object.freeze({getStatus: async () => ({enabled: true, total: previewStickers.length,
      categories: [{id: 'happy', label: '开心', count: previewStickers.length}]}),
      list: async (options = {}) => {
        const limit = listOptions(options, ['limit', 'category']);
        if ('category' in options && (typeof options.category !== 'string' || !options.category ||
            options.category.length > 120 || /[\x00-\x1f\\/]/.test(options.category) ||
            ['.', '..'].includes(options.category) ||
            (options.category.includes(':') && !options.category.startsWith('x:') && !options.category.startsWith('pack:')))) invalidBusiness();
        return previewStickers.filter(item => !options.category || item.category === options.category)
          .slice(0, limit).map(item => ({...item, tags: [...item.tags]}));
      }, rescan: async () => { request('stickers.rescan', {}); return null; }}),
    diagnostics: Object.freeze({summary: async () => ({running: status.running, ready: status.ready,
      bridgeConnected: status.bridgeConnected, wechatConnected: status.wechatConnected,
      uptimeSeconds: Math.min(Number.MAX_SAFE_INTEGER, Math.max(0, Math.trunc(status.uptimeSeconds))), hasError: false,
      counters: {received: 0, replied: 0, sent: 0, failed: 0},
      bridge: {uiaReady: false, listenerReady: false, lastSeenSeconds: -1}})}),
    plugins: Object.freeze({list: async (options = {}) => {
      const limit = listOptions(options, ['limit']);
      return previewPlugins.slice(0, limit).map(item => ({...item}));
    }}),
    window: Object.freeze({minimize: async () => { request('window.minimize', {}); return null; },
      maximize: async () => { request('window.maximize', {}); return null; },
      restore: async () => { request('window.restore', {}); return null; }}),
    events: Object.freeze({on, off: (name, listener) => {
      if (listeners.has(name)) listeners.get(name).delete(listener);
    }}),
    navigation: Object.freeze({getCurrent: async () => Object.freeze({page: currentPage}),
      navigate: async page => {
        if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
        if (page !== currentPage) {
          currentPage = page;
          emit('navigation.changed', {page});
        }
        request('navigation.navigate', {page});
        return null;
      }, openNative: async page => {
      if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
      if (page !== currentPage) {
        currentPage = page;
        emit('navigation.changed', {page});
      }
      window.dispatchEvent(new CustomEvent('whale-preview:navigate', {detail: {page}}));
      return null;
    }}),
  }), writable: false, configurable: false});
  window.whalePreview = Object.freeze({setRuntime(next) {
    for (const key of Object.keys(next)) {
      if (!(key in status) || typeof next[key] !== typeof status[key]) throw new Error('Invalid mock status');
    }
    status = {...status, ...next};
    emit('runtime.changed', snapshot());
  }, onOperation(listener) {
    window.addEventListener('whale-preview:operation', listener);
    return () => window.removeEventListener('whale-preview:operation', listener);
  }});
})();
