import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import WebSocket from 'ws';
import { createSignalingServer, computeAuthProof } from '../src/server.mjs';

function connectWs(url) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    ws.once('open', () => resolve(ws));
    ws.once('error', reject);
  });
}

function nextMessage(ws, predicate = null) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('等待 WebSocket 消息超时')), 3000);
    const onMsg = (data) => {
      const parsed = JSON.parse(data.toString('utf8'));
      if (!predicate || predicate(parsed)) {
        clearTimeout(timer);
        ws.off('message', onMsg);
        resolve(parsed);
      }
    };
    ws.on('message', onMsg);
  });
}

test('DeskLink 信令服务器：传统访问码 HMAC 鉴权与 WebRTC SDP 转发', async () => {
  const server = createSignalingServer();
  const addr = await server.listen(0, '127.0.0.1');
  const wsUrl = `ws://127.0.0.1:${addr.port}/ws`;

  const hostWs = await connectWs(wsUrl);
  const clientWs = await connectWs(wsUrl);

  try {
    const authSalt = 'a1b2c3d4e5f60708';
    const accessCode = 'MySuperSecret2026!';
    const authVerifier = crypto
      .createHash('sha256')
      .update(`${authSalt}:${accessCode}`)
      .digest('hex');

    hostWs.send(
      JSON.stringify({
        type: 'register_host',
        deviceId: 'desktop-5070ti',
        deviceName: '我的台式机 (RTX 5070 Ti)',
        authSalt,
        authVerifier,
        capabilities: { videoCodecs: ['h264'], maxFps: 120 },
        localAddresses: ['10.129.171.166'],
      }),
    );
    const regReply = await nextMessage(hostWs);
    assert.equal(regReply.type, 'host_registered');

    clientWs.send(
      JSON.stringify({
        type: 'request_challenge',
        targetDeviceId: 'desktop-5070ti',
        clientName: 'iPad Air',
        clientPlatform: 'ipados',
      }),
    );
    const challenge = await nextMessage(clientWs);
    const proof = computeAuthProof(authVerifier, challenge.nonce);

    const clientReadyP = nextMessage(clientWs);
    const hostReadyP = nextMessage(hostWs);

    clientWs.send(
      JSON.stringify({
        type: 'connect_session',
        sessionId: challenge.sessionId,
        targetDeviceId: 'desktop-5070ti',
        proof,
      }),
    );

    const [clientReady, hostReady] = await Promise.all([clientReadyP, hostReadyP]);
    assert.equal(clientReady.type, 'session_ready');
    assert.equal(hostReady.type, 'session_ready');
  } finally {
    hostWs.close();
    clientWs.close();
    await server.close();
  }
});

test('DeskLink 账号体系：同账号注册登录、台式机上线自动发现与免密一键建连', async () => {
  const server = createSignalingServer();
  const addr = await server.listen(0, '127.0.0.1');
  const baseHttp = `http://127.0.0.1:${addr.port}`;
  const wsUrl = `ws://127.0.0.1:${addr.port}/ws`;

  // 1. 注册账号
  const regRes = await fetch(`${baseHttp}/api/auth/register`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      username: 'bjh',
      password: 'Password123',
      displayName: 'BJH',
    }),
  });
  assert.equal(regRes.status, 200);
  const { token, accountId } = await regRes.json();
  assert.ok(token && accountId);

  // 2. 笔记本先用同一账号登录并订阅设备目录
  const laptopWs = await connectWs(wsUrl);
  const hostWs = await connectWs(wsUrl);

  try {
    laptopWs.send(
      JSON.stringify({
        type: 'account_login',
        token,
        deviceId: 'bjh-lenovo',
        deviceName: 'BJH的LENOVO',
        category: 'computer',
        platform: 'windows',
      }),
    );
    const authOk = await nextMessage(laptopWs, (m) => m.type === 'account_authenticated');
    assert.equal(authOk.username, 'bjh');

    // 3. 台式机登录同一账号上线 -> 笔记本自动实时收到设备更新
    const pushedDevicesP = nextMessage(
      laptopWs,
      (m) => m.type === 'account_devices' && m.devices.some((d) => d.deviceId === 'chinami-436ncau' && d.hostOnline),
    );
    hostWs.send(
      JSON.stringify({
        type: 'register_host',
        deviceId: 'chinami-436ncau',
        deviceName: 'CHINAMI-436NCAU',
        authSalt: 'salt1234',
        authVerifier: '00'.repeat(32),
        accountToken: token,
        localAddresses: ['10.129.171.166'],
        directPort: 19820,
        capabilities: { maxFps: 120 },
      }),
    );
    const pushed = await pushedDevicesP;
    const desktop = pushed.devices.find((d) => d.deviceId === 'chinami-436ncau');
    assert.ok(desktop && desktop.hostOnline === true && desktop.category === 'computer');

    // 4. 笔记本同账号一键免密进入台式机桌面
    const laptopReadyP = nextMessage(laptopWs, (m) => m.type === 'session_ready');
    const hostReadyP = nextMessage(hostWs, (m) => m.type === 'session_ready');
    laptopWs.send(
      JSON.stringify({
        type: 'connect_account_device',
        targetDeviceId: 'chinami-436ncau',
        clientName: 'BJH的LENOVO',
        clientPlatform: 'windows',
      }),
    );
    const [laptopReady, hostReady] = await Promise.all([laptopReadyP, hostReadyP]);
    assert.equal(laptopReady.sessionId, hostReady.sessionId);
  } finally {
    laptopWs.close();
    hostWs.close();
    await server.close();
  }
});
