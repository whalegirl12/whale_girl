'use strict';

const memoryBackup = require('../memory/backup');

// HTTP 停止脚本与桌面 stdin 共用同一保存条件。给脚本的 10 秒请求留出写盘时间。
async function prepareStop(runtime, timeoutMs = 4000) {
  const { store, config } = runtime;
  let timer;
  try {
    const drained = await Promise.race([
      store.drain().then(() => true),
      new Promise(resolve => { timer = setTimeout(() => resolve(false), timeoutMs); }),
    ]);
    if (!drained) return false;
    store.flush();
    for (const chat of store.chatStore.chats.values()) {
      if (chat.dirtyMeta || chat.dirtySummary) return false;
    }
    // 空库无需快照，写盘失败会抛错。不要把路径或记忆内容带到响应中。
    memoryBackup.writeSnapshot(config, 'before-stop');
    return true;
  } catch {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

module.exports = { prepareStop };
