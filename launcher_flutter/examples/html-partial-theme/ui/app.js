async function start() {
  const status = document.querySelector('.card p');
  try {
    await whale.ready();
    const refresh = document.querySelector('#refresh');
    if (refresh) refresh.addEventListener('click', async () => {
      try {
        const runtime = await whale.runtime.getStatus();
        status.textContent = runtime.running ? '内核运行中' : '内核未启动';
      } catch (_) { status.textContent = '读取失败，请稍后重试。'; }
    });
    const native = document.querySelector('#open-native');
    if (native) native.addEventListener('click', async () => {
      try { await whale.navigation.openNative('settings'); }
      catch (_) { status.textContent = '原生设置暂不可用，请使用宿主导航。'; }
    });
    status.textContent = '主题已就绪，可继续使用宿主业务。';
    await whale.theme.ready();
  } catch (_) {
    status.textContent = '主题加载失败，可返回原生页面。';
  }
}
start();
