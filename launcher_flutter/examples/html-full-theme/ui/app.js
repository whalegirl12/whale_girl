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



const statusLabel = document.querySelector('#runtime-label');
const versionLabel = document.querySelector('#app-version');
const pill = document.querySelector('.pill');
const $ = selector => document.querySelector(selector);
const notice = $('#notice');
function reportError(error) {
  notice.classList.add('error');
  notice.textContent = `操作未完成（${error.code || 'ERROR'}），可以打开原生设置继续。`;
}
async function run(button, action, message) {
  button.disabled = true;
  try {
    await action();
    notice.classList.remove('error');
    notice.textContent = message;
  } catch (error) { reportError(error); }
  finally { button.disabled = false; }
}
function renderRuntime(status) {
  statusLabel.textContent = status.running ? '鲸鲸内核运行中' : '鲸鲸内核未启动';
  pill.classList.toggle('ready', status.ready === true);
  $('#connection-state').textContent = `微信桥接：${status.bridgeConnected ? '已连接' : '未连接'} · 微信：${status.wechatConnected ? '已连接' : '未连接'}`;
}
function renderNavigation({page}) {
  const supported = ['status', 'persona', 'reminders', 'bridge', 'settings', 'stickers', 'diagnostics', 'plugins', 'voice', 'moments'];
  const visible = supported.includes(page) ? page : 'status';
  for (const panel of document.querySelectorAll('[data-theme-section]')) {
    panel.hidden = !panel.dataset.themeSection.split(' ').includes(visible);
  }
  for (const button of document.querySelectorAll('[data-theme-page]')) {
    if (button.dataset.themePage === visible) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
  }
}
async function loadPersonas() {
  const select = $('#persona-list');
  let items;
  try {
    items = await whale.persona.list();
  } catch {
    items = null;
  }
  if (!items?.length) {
    const option = document.createElement('option');
    option.textContent = items ? '暂无人设预设' : '暂时无法读取人设';
    option.value = '';
    select.replaceChildren(option);
    $('#select-persona').disabled = true;
    return;
  }
  select.replaceChildren(...items.map(item => {
    const option = document.createElement('option');
    option.value = item.id;
    option.textContent = item.name;
    return option;
  }));
  $('#select-persona').disabled = false;
}
async function start() {
  const app = await whale.ready();
  await globalThis.__loadTideMotion?.();
  versionLabel.textContent = `鲸鲸 ${app.version} · SDK ${app.sdkVersion}`;
  renderRuntime(await whale.runtime.getStatus());
  whale.events.on('runtime.changed', renderRuntime);
  whale.events.on('navigation.changed', renderNavigation);
  renderNavigation(await whale.navigation.getCurrent());
  // 可选业务读取失败仍应显示工作台，让用户保留原生恢复入口。
  await whale.theme.ready();
  await loadPersonas();
  await Promise.all([refreshThemeReminders(), refreshThemeBusiness(), refreshThemeSettingsPanels()]);
  if (!notice.classList.contains('error')) notice.textContent = '工作台已就绪，业务写入由宿主确认。';
}
for (const button of document.querySelectorAll('[data-theme-page]')) {
  button.addEventListener('click', () => run(button,
    () => whale.navigation.navigate(button.dataset.themePage), '已切换工作台页面。'));
}
for (const button of document.querySelectorAll('[data-page]')) {
  button.addEventListener('click', () => run(button,
    () => whale.navigation.openNative(button.dataset.page), '已打开原生页面。'));
}
$('#open-settings').addEventListener('click', event => run(event.currentTarget,
  () => whale.navigation.openNative('settings'), '已打开原生设置。'));
$('#select-persona').addEventListener('click', event => run(event.currentTarget,
  () => whale.persona.select($('#persona-list').value), '已请求应用人设。'));
setupTideControls();
start().catch(error => {
  statusLabel.textContent = `主题 SDK 暂不可用 (${error.code || 'ERROR'})`;
  reportError(error);
});
function setupTideControls() {
  const start = $('#start-runtime');
  const stop = $('#stop-runtime');
  const motion = $('#disable-motion');
  if (!start || !stop || !motion) return;
  start.addEventListener('click', event => run(event.currentTarget,
    () => whale.runtime.start(), '已请求启动内核。'));
  stop.addEventListener('click', event => run(event.currentTarget,
    () => whale.runtime.stop(), '已请求停止内核。'));
  async function loadMotionPreference() {
    try {
      const disabled = await whale.storage.get('disableMotion');
      motion.checked = disabled === true;
      document.body.classList.toggle('motion-disabled', motion.checked);
    } catch (error) { motion.checked = false; }
  }
  motion.addEventListener('change', async event => {
    const value = motion.checked;
    document.body.classList.toggle('motion-disabled', value);
    try { await whale.storage.set('disableMotion', value); }
    catch (error) { motion.checked = !value; document.body.classList.toggle('motion-disabled', !value); reportError(error); }
  });
  globalThis.__loadTideMotion = loadMotionPreference;
  whale.events.on('storage.changed', change => {
    if (change?.operation === 'clear' || [change?.key, ...(change?.keys || [])].includes('disableMotion')) {
      loadMotionPreference();
    }
  });
}