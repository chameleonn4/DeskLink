import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';

const require = createRequire(new URL('../signaling-server/package.json', import.meta.url));
const WebSocket = require('ws');

const projectRoot = path.resolve(import.meta.dirname, '..');
const hostExe = path.join(projectRoot, 'host-windows', 'target', 'release', 'desklink-host.exe');
const tmpConfig = path.join(projectRoot, 'host-windows', 'config.e2e.tmp.json');

function nextMsg(ws) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('等待 Host 响应超时')), 5000);
    ws.once('message', (d) => {
      clearTimeout(timer);
      resolve(JSON.parse(d.toString('utf8')));
    });
  });
}

async function waitForWs(url, retries = 30) {
  for (let i = 0; i < retries; i++) {
    try {
      const ws = await new Promise((resolve, reject) => {
        const s = new WebSocket(url);
        s.once('open', () => resolve(s));
        s.once('error', reject);
      });
      return ws;
    } catch {
      await new Promise((r) => setTimeout(r, 200));
    }
  }
  throw new Error(`无法连接 ${url}`);
}

const testPort = 19899;
const testCode = 'E2E-2K120-PASS';
if (fs.existsSync(tmpConfig)) fs.unlinkSync(tmpConfig);

const hostProc = spawn(
  hostExe,
  ['--config', tmpConfig, '--listen', `127.0.0.1:${testPort}`, '--access-code', testCode],
  { stdio: ['ignore', 'pipe', 'pipe'] },
);

let hostLogs = '';
hostProc.stdout.on('data', (d) => {
  hostLogs += d.toString('utf8');
});
hostProc.stderr.on('data', (d) => {
  hostLogs += d.toString('utf8');
});

try {
  const ws = await waitForWs(`ws://127.0.0.1:${testPort}/ws`);
  try {
    // 1. 请求挑战，检查 2K 120Hz 能力申报与显示器枚举
    ws.send(JSON.stringify({ type: 'request_challenge', targetDeviceId: 'any' }));
    const ch = await nextMsg(ws);
    assert.equal(ch.type, 'challenge');
    assert.equal(ch.capabilities.maxFps, 120, 'Host 必须申报支持至少 120 FPS');
    const primary = ch.capabilities.displays[0];
    assert.ok(primary && primary.width >= 2560 && primary.height >= 1440, `主屏应至少为 2K，实际: ${JSON.stringify(primary)}`);

    // 2. 错误密码校验必须被拒绝
    const badVerifier = crypto.createHash('sha256').update(`${ch.authSalt}:wrong`).digest();
    const badProof = crypto.createHmac('sha256', badVerifier).update(ch.nonce).digest('hex');
    ws.send(
      JSON.stringify({
        type: 'connect_session',
        sessionId: ch.sessionId,
        targetDeviceId: ch.targetDeviceId,
        proof: badProof,
      }),
    );
    const badRes = await nextMsg(ws);
    assert.equal(badRes.type, 'error');
    assert.equal(badRes.code, 'AUTH_FAILED');

    // 3. 正确密码 HMAC-SHA256 鉴权 -> 创建真实 WebRTC 会话
    ws.send(JSON.stringify({ type: 'request_challenge', targetDeviceId: 'any' }));
    const ch2 = await nextMsg(ws);
    const okVerifier = crypto.createHash('sha256').update(`${ch2.authSalt}:${testCode}`).digest();
    const okProof = crypto.createHmac('sha256', okVerifier).update(ch2.nonce).digest('hex');
    ws.send(
      JSON.stringify({
        type: 'connect_session',
        sessionId: ch2.sessionId,
        targetDeviceId: ch2.targetDeviceId,
        proof: okProof,
        preferences: {
          preferredCodec: 'h264',
          targetFps: 120,
          targetBitrateKbps: 24000,
          qualityPreset: 'ultra_2k_120',
          displayId: 0,
        },
      }),
    );
    const ready = await nextMsg(ws);
    assert.equal(ready.type, 'session_ready');
    assert.equal(ready.role, 'client');

    console.log('✅ E2E 联调通过！');
    console.log(`   主显示器: ${primary.name} (${primary.width}x${primary.height})`);
    console.log(`   支持最大帧率: ${ch.capabilities.maxFps} FPS`);
    console.log(`   HMAC-SHA256 双向鉴权 + WebRTC 会话初始化: OK`);
  } finally {
    ws.close();
  }
} catch (err) {
  console.error('❌ E2E 失败:', err);
  console.error('Host logs:\n', hostLogs);
  process.exitCode = 1;
} finally {
  hostProc.kill();
  if (fs.existsSync(tmpConfig)) fs.unlinkSync(tmpConfig);
}
