'use strict';

/** HTTP 基础设施：JSON 响应、请求体读取、SSE、路径参数清洗、MIME 表。 */

const KiB = 1024;
const MiB = 1024 * KiB;

/**
 * 默认请求体上限：2 MiB（按 UTF-8 字节计）。这是所有 JSON 路由的公共契约，
 * 不是某个接口的偶然限制；超过它的正常业务请求必须走显式的更大上限（见 BODY_LIMITS）
 * 或独立上传协议，不能靠调大全局默认值。
 */
const MAX_BODY = 2 * MiB;

/**
 * 少数需要更大请求体的路由在这里统一登记，路由只能引用这里的名字，不再散落魔法数。
 * 每个值都要能说明「为什么业务上不会超过它」（详见 docs/统一调度规范.md「HTTP 请求体上限契约」）：
 *   - settingsProbe：/api/settings/test-service 可带临时服务商配置/Key 列表做连通性探测；
 *   - visionImage：/api/vision 的 Base64 图片（前端单图通常 < 8 MiB，留到 12 MiB）；
 *   - stickerSemantic：含义/识别/匹配/重扫，只收文本与短元数据；
 *   - stickerPackSmall / stickerPackLarge：表情包包管理；preview/install 收 16 MiB ZIP 的 Base64（约 22.4 MB），
 *     其余动作只收小对象。上传单图/多图另见 routes/stickers.js 按 MAX_FILE_BYTES 推导的上限。
 */
const BODY_LIMITS = Object.freeze({
  settingsProbe: 4 * MiB,
  visionImage: 12 * MiB,
  stickerSemantic: 64 * KiB,
  stickerPackSmall: 256 * KiB,
  stickerPackLarge: 22 * MiB,
});

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.gif': 'image/gif',
  '.jpeg': 'image/jpeg',
  '.jpg': 'image/jpeg',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.json': 'application/json; charset=utf-8',
  '.woff2': 'font/woff2',
};

function json(res, status, data) {
  if (res.destroyed || res.writableEnded) return;
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

/**
 * 读取 JSON 对象请求体。
 *
 * 错误契约（KCOMM-P2-01）：
 *   - 超过 limit（默认 MAX_BODY）：立即以 statusCode=413「请求体太大」拒绝，但继续监听并丢弃
 *     剩余请求体直到读完 —— 直接 destroy 会让客户端只看到连接重置、收不到 413；
 *     Router 统一把它写成 JSON `{ ok:false, error:'请求体太大' }`，路由不得吞掉 413 改成 400。
 *   - 非法 JSON / 非对象 JSON：statusCode=400，分别对应「JSON 格式错误」「请求内容必须是 JSON 对象」。
 *   - 空体按 {} 处理。
 * 边界回归：tests/http-body-limits.test.js、tests/http-hardening.test.js。
 */
function readBody(req, limit = MAX_BODY) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    let tooLarge = false;
    req.on('data', (c) => {
      if (tooLarge) return;
      size += c.length;
      if (size > limit) {
        tooLarge = true;
        chunks.length = 0;
        reject(Object.assign(new Error('请求体太大'), { statusCode: 413 }));
        return; // 继续把请求体读完但丢弃：直接 destroy 会让调用方收不到 413
      }
      chunks.push(c);
    });
    req.on('end', () => {
      if (tooLarge) return;
      const raw = Buffer.concat(chunks).toString('utf8');
      if (!raw.trim()) return resolve({});
      try {
        const value = JSON.parse(raw);
        if (!value || typeof value !== 'object' || Array.isArray(value)) {
          throw new Error('请求内容必须是 JSON 对象');
        }
        resolve(value);
      } catch {
        reject(Object.assign(new Error('JSON 格式错误'), { statusCode: 400 }));
      }
    });
    req.once('aborted', () => {
      chunks.length = 0;
      reject(Object.assign(new Error('请求已中断'), { statusCode: 400 }));
    });
    req.on('error', reject);
  });
}

function sseInit(res) {
  res.writeHead(200, {
    'Content-Type': 'text/event-stream; charset=utf-8',
    'Cache-Control': 'no-cache, no-transform',
    Connection: 'keep-alive',
    'X-Accel-Buffering': 'no',
  });
  if (res.flushHeaders) res.flushHeaders();
}

function sseSend(res, obj) {
  if (res.writableEnded) return false;
  res.write(`data: ${JSON.stringify(obj)}\n\n`);
  return true;
}

function sanitizeId(id) {
  return String(id || 'default').replace(/[^\w\-.:]/g, '').slice(0, 80) || 'default';
}

module.exports = { MAX_BODY, BODY_LIMITS, MIME, json, readBody, sseInit, sseSend, sanitizeId };
