/// Injected before theme scripts so page authors can await whale.ready().
const themeSdkScript = r'''
(() => {
  if (window.whale) return;
  let initialized;
  const ready = new Promise(resolve => { initialized = resolve; });
  const initialize = () => {
    if (window.flutter_inappwebview?.callHandler) initialized();
  };
  window.addEventListener('flutterInAppWebViewPlatformReady', initialize);
  initialize();
  const listeners = new Map([
    ['runtime.changed', new Set()],
    ['settings.changed', new Set()],
    ['navigation.changed', new Set()],
    ['storage.changed', new Set()]
  ]);
  const requestPrefix = `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`;
  let requestSequence = 0;
  for (const name of listeners.keys()) {
    window.addEventListener(`whale:${name}`, event => {
      const value = Object.freeze({...event.detail});
      for (const listener of [...listeners.get(name)]) {
        try { listener(value); }
        catch (_) { /* One theme callback must not break other subscribers. */ }
      }
    });
  }
  function on(name, listener) {
    if (!listeners.has(name) || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.get(name).add(listener);
    return () => listeners.get(name).delete(listener);
  }
  async function call(method, params = {}, timeoutMs = 5000) {
    const id = `${requestPrefix}-${++requestSequence}`;
    let timer;
    let expired = false;
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => {
        expired = true;
        reject(Object.assign(new Error('THEME_TIMEOUT'), {code: 'THEME_TIMEOUT'}));
      }, timeoutMs);
    });
    try {
      return await Promise.race([timeout, (async () => {
        await ready;
        if (expired) return;
        const response = await window.flutter_inappwebview.callHandler(
          'whaleTheme', {id, method, params});
        if (response?.id !== id) throw Object.assign(
          new Error('INVALID_RESPONSE_ID'), {code: 'INVALID_RESPONSE_ID'});
        if (!response?.ok) throw Object.assign(
          new Error(response?.error?.code || 'HOST_ERROR'), response?.error);
        return response.result;
      })()]);
    } finally { clearTimeout(timer); }
  }
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    ready: () => call('app.getInfo'),
    theme: Object.freeze({ready: () => call('theme.ready')}),
    app: Object.freeze({getInfo: () => call('app.getInfo')}),
    runtime: Object.freeze({getStatus: () => call('runtime.getStatus'),
      start: () => call('runtime.start', {}, 60000), stop: () => call('runtime.stop', {}, 60000),
      restart: () => call('runtime.restart', {}, 60000)}),
    storage: Object.freeze({get: key => call('storage.get', {key}),
      set: (key, value) => call('storage.set', {key, value}),
      remove: key => call('storage.remove', {key}), clear: () => call('storage.clear')}),
    settings: Object.freeze({get: () => call('settings.get'),
      update: patch => call('settings.update', {patch}, 60000)}),
    persona: Object.freeze({presets: Object.freeze({list: () => call('persona.presets.list'), create: (name, expectedSourcePreset) => call('persona.presets.create', {name, expectedSourcePreset}, 60000), rename: (id, name) => call('persona.presets.rename', {id, name}, 60000), delete: id => call('persona.presets.delete', {id}, 60000)}), get: () => call('persona.get'),
      update: (patch, expectedSourcePreset) => call('persona.update', {patch, expectedSourcePreset}, 60000),
      list: () => call('persona.list'),
      select: id => call('persona.select', {id}, 60000)}),
    reminders: Object.freeze({getSettings: () => call('reminders.getSettings'),
      updateSettings: patch => call('reminders.updateSettings', {patch}, 60000),
      list: ({limit} = {}) => call('reminders.list',
      limit === undefined ? {} : {limit}),
      create: reminder => call('reminders.create', reminder, 60000),
      cancel: id => call('reminders.cancel', {id}, 60000)}),
    voice: Object.freeze({providers: () => call('voice.providers', {}, 60000), models: provider => call('voice.models', {provider}, 60000), voices: (provider, model) => call('voice.voices', {provider, model}, 60000), getStatus: () => call('voice.getStatus'), getSettings: () => call('voice.getSettings'), update: patch => call('voice.update', {patch}, 60000)}),
    moments: Object.freeze({list: (options = {}) => call('moments.list', options), getSettings: () => call('moments.getSettings'), update: patch => call('moments.update', {patch}, 60000)}),
    bridge: Object.freeze({restart: () => call('bridge.restart', {}, 60000), getStatus: () => call('bridge.getStatus')}),
    stickers: Object.freeze({getStatus: () => call('stickers.getStatus'),
      list: (options = {}) => call('stickers.list', options),
      rescan: () => call('stickers.rescan', {}, 60000)}),
    diagnostics: Object.freeze({summary: () => call('diagnostics.summary')}),
    plugins: Object.freeze({list: (options = {}) => call('plugins.list', options)}),
    window: Object.freeze({minimize: () => call('window.minimize'),
      maximize: () => call('window.maximize'), restore: () => call('window.restore')}),
    capabilities: Object.freeze({get: () => call('capabilities.get')}),
    events: Object.freeze({on, off: (name, listener) => {
      if (listeners.has(name)) listeners.get(name).delete(listener);
    }}),
    navigation: Object.freeze({getCurrent: () => call('navigation.getCurrent'),
      navigate: page => call('navigation.navigate', {page}),
      openNative: page => call('navigation.openNative', {page})})
  }), writable: false, configurable: false});
})();
''';
