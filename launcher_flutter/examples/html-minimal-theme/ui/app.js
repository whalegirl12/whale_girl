async function start() {
  const app = await whale.ready();
  const status = document.querySelector('.status');
  status.textContent = `鲸鲸 ${app.version} · 主题已就绪`;
  document.querySelector('#refresh')?.addEventListener('click', async () => {
    try { const runtime = await whale.runtime.getStatus(); status.textContent = runtime?.running ? '内核运行中' : '内核已停止'; }
    catch (_) { status.textContent = '状态暂不可用'; }
  });
  document.querySelector('#open-native')?.addEventListener('click', () => whale.navigation.openNative('settings'));
  await whale.theme.ready();
}
start().catch(() => { const status = document.querySelector('.status'); if (status) status.textContent = '主题加载失败，可使用原生页面恢复'; });
