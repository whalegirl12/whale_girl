'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
(async () => {
  const items = JSON.parse(fs.readFileSync('assets.json', 'utf8'));
  let next = 0;
  let failed = false;
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
  async function worker() {
    while (!failed && next < items.length) {
    const index = next++;
    const item = items[index];
    let complete = false;
    for (let attempt = 1; attempt <= 4 && !complete; attempt++) {
      try {
        console.log(`Downloading preset ${index + 1}/${items.length} (attempt ${attempt}/4)`);
        const response = await fetch(item.url, { signal: AbortSignal.timeout(90000) });
        if (!response.ok) throw new Error('Asset download failed: HTTP ' + response.status);
        const data = Buffer.from(await response.arrayBuffer());
        if (crypto.createHash('sha256').update(data).digest('hex') !== item.sha256) throw new Error('Asset checksum mismatch');
        const target = path.join(process.argv[2], item.path);
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.writeFileSync(target, data);
        complete = true;
      } catch (error) {
        if (error.message.includes('checksum mismatch') || error.message.includes('HTTP 4')) throw error;
        if (attempt === 4) throw error;
        await sleep(attempt * 1500);
      }
    }
    }
  }
  try { await Promise.all(Array.from({length: 2}, worker)); }
  catch (error) { failed = true; throw error; }
})().catch(error => { console.error(error.message, error.cause?.code || ''); process.exitCode = 1; });
