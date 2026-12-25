function setupThemeReminders() {
  const find = id => document.querySelector(`#${id}`);
  const list = find('reminder-list');
  if (!list) return async () => {};
  const notice = find('reminder-notice');
  const showError = error => { notice.textContent = `提醒操作未完成（${error.code || 'ERROR'}）。输入已保留，可重试。`; };
  async function refresh() {
    try {
      const items = await whale.reminders.list({limit: 20});
      list.replaceChildren(...items.map(item => {
        const row = document.createElement('li');
        const label = document.createElement('span');
        label.textContent = `${item.text || '提醒'} · ${item.chatId || ''} · ${item.status || ''}`;
        row.append(label);
        if (!['cancelled', 'sent', 'failed'].includes(item.status)) {
          const cancel = document.createElement('button');
          cancel.textContent = '取消提醒';
          cancel.addEventListener('click', () => action(cancel, async () => {
            await whale.reminders.cancel(item.id);
            await refresh();
          }));
          row.append(cancel);
        }
        return row;
      }));
      notice.textContent = items.length ? `已读取 ${items.length} 条提醒。` : '暂无提醒。';
    } catch (error) { showError(error); }
  }
  async function action(button, operation) {
    button.disabled = true;
    try { await operation(); } catch (error) { showError(error); }
    finally { button.disabled = false; }
  }
  find('refresh-reminders').addEventListener('click', event => action(event.currentTarget, refresh));
  find('create-reminder').addEventListener('click', event => action(event.currentTarget, async () => {
    const chatId = find('reminder-chat').value.trim();
    const text = find('reminder-text').value.trim();
    const dueAt = new Date(find('reminder-at').value).getTime();
    if (!chatId || !text || !Number.isFinite(dueAt) || dueAt <= Date.now()) {
      throw {code: 'INVALID_PARAMS'};
    }
    await whale.reminders.create({chatId, text, dueAt, chatType: find('reminder-type').value});
    find('reminder-text').value = '';
    await refresh();
  }));
  return refresh;
}
const refreshThemeReminders = setupThemeReminders();

function setupThemeBusiness() {
  const find = id => document.querySelector(`#${id}`);
  if (!find('business-tools')) return async () => {};
  const errorText = error => `读取未完成（${error.code || 'ERROR'}），可重试。`;
  let canRescan = false;
  async function loadStickers() {
    try {
      const [status, items] = await Promise.all([whale.stickers.getStatus(), whale.stickers.list({limit: 20})]);
      find('sticker-summary').textContent = `${status.enabled ? '已启用' : '未启用'} · ${status.total} 个表情 · ${status.categories.length} 个分类`;
      find('sticker-items').replaceChildren(...items.map(item => {
        const row = document.createElement('li');
        row.textContent = `${item.label} · ${item.tags.join('、') || '暂无标签'}`;
        return row;
      }));
    } catch (error) { find('sticker-summary').textContent = errorText(error); }
  }
  async function loadDiagnostics() {
    try {
      const data = await whale.diagnostics.summary();
      find('diagnostic-summary').textContent = `${data.ready ? '服务就绪' : '服务未就绪'} · 接收 ${data.counters.received} · 回复 ${data.counters.replied} · 失败 ${data.counters.failed}${data.hasError ? ' · 存在异常，请打开原生诊断' : ''}`;
    } catch (error) { find('diagnostic-summary').textContent = errorText(error); }
  }
  async function loadPlugins() {
    const list = find('installed-plugins');
    try {
      const items = await whale.plugins.list({limit: 20});
      list.replaceChildren(...items.map(item => {
        const row = document.createElement('li');
        row.textContent = `${item.name} ${item.version} · ${item.kind === 'theme' ? '主题包' : item.enabled ? '已启用' : '未启用'}`;
        return row;
      }));
      find('plugin-summary').textContent = items.length ? `显示 ${items.length} 项。` : '暂无已安装插件或主题。';
    } catch (error) { find('plugin-summary').textContent = errorText(error); }
  }
  async function refresh() {
    await Promise.all([loadStickers(), loadDiagnostics(), loadPlugins()]);
    try {
      canRescan = (await whale.capabilities.get()).stickersWrite === true;
    } catch (_) { canRescan = false; }
    find('rescan-stickers').disabled = !canRescan;
  }
  find('refresh-business').addEventListener('click', async event => {
    const button = event.currentTarget;
    button.disabled = true;
    try { await refresh(); } finally { button.disabled = false; }
  });
  find('rescan-stickers').addEventListener('click', async event => {
    const button = event.currentTarget;
    button.disabled = true;
    try {
      await whale.stickers.rescan();
      find('business-notice').textContent = '表情包已重新扫描。';
      await loadStickers();
    } catch (error) { find('business-notice').textContent = `重扫未完成（${error.code || 'ERROR'}），可重试。`; }
    finally { button.disabled = !canRescan; }
  });
  return refresh;
}
const refreshThemeBusiness = setupThemeBusiness();

function setupThemeSettingsPanels() {
  const find = id => document.querySelector(`#${id}`);
  if (!find('theme-settings-panels')) return async () => {};
  const definitions = {
    voice: {read: () => whale.voice.getSettings(), save: patch => whale.voice.update(patch),
      fields: {enabled:'boolean',probability:'number',timeout:'number',speed:'number'}},
    moments: {read: () => whale.moments.getSettings(), save: patch => whale.moments.update(patch),
      fields: {featureEnabled:'boolean',enabled:'boolean',withImage:'boolean',interval:'number',maxPerDay:'number'}},
    persona: {read: () => whale.persona.get(), save: (patch, source) => whale.persona.update(patch, source),
      fields: {name:'string',job:'string',personality:'string'}},
    rules: {read: () => whale.reminders.getSettings(), save: patch => whale.reminders.updateSettings(patch),
      fields: {enabled:'boolean',maxPerDay:'number',quietAfterMinutes:'number'}},
  };
  const snapshots = new Map();
  const versions = new Map();
  const edits = new Map();
  const saving = new Set();
  for (const [key, definition] of Object.entries(definitions)) {
    for (const field of Object.keys(definition.fields)) {
      const id = `${key}-${field}`;
      const changed = () => edits.set(id, (edits.get(id) || 0) + 1);
      find(id).addEventListener('input', changed);
      find(id).addEventListener('change', changed);
    }
  }
  async function load(key) {
    if (saving.has(key)) return;
    const ticket = (versions.get(key) || 0) + 1;
    versions.set(key, ticket);
    const before = new Map(edits);
    const definition = definitions[key];
    try {
      const snapshot = await definition.read();
      if (versions.get(key) !== ticket || saving.has(key)) return;
      const previous = snapshots.get(key);
      if (key === 'persona' && previous && previous.sourcePreset !== snapshot.sourcePreset &&
          Object.entries(definition.fields).some(([field, type]) => {
            const input = find(`${key}-${field}`);
            return type === 'boolean' ? input.checked !== (previous[field] === true) : input.value !== String(previous[field] ?? '');
          })) {
        find(`${key}-result`).textContent = '当前人设已变更（PERSONA_CONFLICT），编辑已保留，请在原生页面确认。';
        return;
      }
      snapshots.set(key, snapshot);
      for (const [field, type] of Object.entries(definition.fields)) {
        const id = `${key}-${field}`;
        if ((edits.get(id) || 0) !== (before.get(id) || 0)) continue;
        const input = find(id);
        if (type === 'boolean') input.checked = snapshot[field] === true;
        else input.value = snapshot[field] ?? '';
      }
      const unsupported = key === 'voice' && snapshot.supported === false;
      find(`save-${key}`).disabled = unsupported;
      find(`${key}-result`).textContent = unsupported ? '此平台暂不支持语音设置，可使用原生页面查看。' : '已读取，可编辑后保存。';
    } catch (error) { if (versions.get(key) !== ticket || saving.has(key)) return; find(`${key}-result`).textContent = `读取失败（${error.code || 'ERROR'}），可重试。`; }
  }
  for (const [key, definition] of Object.entries(definitions)) {
    find(`reload-${key}`).addEventListener('click', () => load(key));
    find(`save-${key}`).addEventListener('click', async event => {
      if (saving.has(key)) return;
      saving.add(key);
      versions.set(key, (versions.get(key) || 0) + 1);
      const button = event.currentTarget;
      button.disabled = true;
      find(`reload-${key}`).disabled = true;
      try {
        if (!snapshots.has(key)) throw {code:'NOT_READY'};
        const patch = {};
        for (const [field,type] of Object.entries(definition.fields)) {
          const input = find(`${key}-${field}`);
          if(key==='voice' && field==='speed' && snapshots.get(key).provider!=='volcengine') continue;
          if (type === 'boolean') patch[field] = input.checked;
          else if (type === 'number') {
            if (!input.value.trim() || !Number.isFinite(Number(input.value))) throw {code:'INVALID_PARAMS'};
            patch[field] = Number(input.value);
          } else patch[field] = input.value;
        }
        await definition.save(patch, snapshots.get(key).sourcePreset);
        snapshots.set(key, {...snapshots.get(key), ...patch});
        find(`${key}-result`).textContent = '设置已保存。';
      } catch (error) { find(`${key}-result`).textContent = `保存未完成（${error.code || 'ERROR'}），输入已保留。`; }
      finally {
        saving.delete(key);
        button.disabled = key === 'voice' && snapshots.get(key)?.supported === false;
        find(`reload-${key}`).disabled = false;
      }
    });
  }
  return () => Promise.all(Object.keys(definitions).map(load));
}
const refreshThemeSettingsPanels = setupThemeSettingsPanels();



(() => {
  const $ = id => document.querySelector(`#${id}`);
  const notice = $('notice');
  const reportError = error => {
    notice.classList.add('error');
    notice.textContent = `操作未完成（${error.code || 'ERROR'}）。可使用窗口中的原生恢复入口。`;
  };
  const run = async (button, action, success) => {
    button.disabled = true;
    try {
      await action();
      notice.classList.remove('error');
      notice.textContent = success;
    } catch (error) { reportError(error); }
    finally { button.disabled = false; }
  };
  function render(status) {
    for (const [id, value, yes, no] of [
      ['running', status.running, '运行中', '未启动'],
      ['ready', status.ready, '已就绪', '未就绪'],
      ['bridge', status.bridgeConnected, '已连接', '未连接'],
      ['wechat', status.wechatConnected, '已连接', '未连接'],
      ['busy', status.busy, '处理中', '空闲'],
    ]) {
      $(id).textContent = value ? yes : no;
      $(id).classList.toggle('good', value && id !== 'busy');
    }
    $('uptime').textContent = `${Math.max(0, Math.floor(status.uptimeSeconds || 0))} 秒`;
  }
  for (const button of document.querySelectorAll('[data-page]')) {
    button.addEventListener('click', () => run(button,
      () => whale.navigation.openNative(button.dataset.page), '已打开原生页面。'));
  }
  async function loadPersonas() {
    const select = $('persona-list');
    try {
      const presets = await whale.persona.list();
      select.replaceChildren(...presets.map(item => {
        const option = document.createElement('option');
        option.value = item.id;
        option.textContent = item.name;
        return option;
      }));
      $('select-persona').disabled = !presets.length;
      if (!presets.length) select.add(new Option('没有可用预设', ''));
    } catch (error) {
      $('select-persona').disabled = true;
      select.replaceChildren(new Option('暂时无法读取人设', ''));
    }
  }
  $('start-runtime').addEventListener('click', event => run(event.currentTarget,
    () => whale.runtime.start(), '已请求启动内核。'));
  $('stop-runtime').addEventListener('click', event => run(event.currentTarget,
    () => whale.runtime.stop(), '已请求停止内核。'));
  for (const [id, operation, label] of [
    ['minimize-window', 'minimize', '窗口已最小化。'],
    ['maximize-window', 'maximize', '窗口已最大化。'],
    ['restore-window', 'restore', '窗口已还原。'],
  ]) {
    $(id).addEventListener('click', event => run(event.currentTarget,
      () => whale.window[operation](), label));
  }
  $('toggle-appearance').addEventListener('click', event => run(event.currentTarget,
    () => whale.navigation.openNative('themes'), '已打开外观与主题。'));
  $('select-persona').addEventListener('click', event => run(event.currentTarget,
    () => whale.persona.select($('persona-list').value), '已请求应用人设预设。'));
  $('save-display-name').addEventListener('click', event => run(event.currentTarget,
    () => whale.storage.set('displayName', $('display-name').value.trim()), '已保存到当前主题。'));

  async function loadDisplayPreferences() {
    try {
      const compact = await whale.storage.get('compactStatus');
      document.body.classList.toggle('compact-status', compact === true);
      const density = await whale.storage.get('rowDensity');
      document.documentElement.style.setProperty('--row-density',
        typeof density === 'number' && Number.isFinite(density) ? String(Math.min(1.3, Math.max(0.7, density))) : '1');
    } catch (error) {
      $('display-name').placeholder = `存储不可用：${error.code || 'ERROR'}`;
    }
  }

  async function start() {
    const app = await whale.ready();
    $('version').textContent = `鲸鲸 ${app.version} · SDK ${app.sdkVersion}`;
    render(await whale.runtime.getStatus());
    whale.events.on('runtime.changed', render);
    whale.events.on('storage.changed', change => {
      if (change.operation === 'clear' || [change.key, ...(change.keys || [])]
          .some(key => ['compactStatus', 'rowDensity'].includes(key))) {
        void loadDisplayPreferences();
      }
    });
    try {
      const savedName = await whale.storage.get('displayName');
      if (typeof savedName === 'string') $('display-name').value = savedName;
    } catch (error) { $('display-name').placeholder = `存储不可用：${error.code || 'ERROR'}`; }
    await loadDisplayPreferences();
    notice.textContent = '已连接宿主。每次业务写入都由原生宿主确认。';
    await whale.theme.ready();
    await loadPersonas();
    await Promise.all([refreshThemeReminders(), refreshThemeBusiness(), refreshThemeSettingsPanels()]);
  }
  start().catch(reportError);
})();
