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

function nextMessage(ws) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('等待 WebSocket 消息超时')), 3000);
    ws.once('message', (data) => {
      clearTimeout(timer);
      resolve(JSON.parse(data.toString('utf8')));
    });
  });
}

test('DeskLink 信令服务器：Host 注册、HMAC 鉴权与 WebRTC SDP/ICE 转发完整流程', async () => {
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

    // 1. Host 注册
    hostWs.send(
      JSON.stringify({
        type: 'register_host',
        deviceId: 'desktop-5070ti',
        deviceName: '我的台式机 (RTX 5070 Ti)',
        authSalt,
        authVerifier,
        capabilities: { videoCodecs: ['h264', 'hevc'], maxFps: 60 },
        localAddresses: ['192.168.1.88'],
      }),
    );
    const regReply = await nextMessage(hostWs);
    assert.equal(regReply.type, 'host_registered');
    assert.equal(regReply.deviceId, 'desktop-5070ti');

    // 2. Client 发起错误密码尝试 -> 必须拒绝
    clientWs.send(
      JSON.stringify({
        type: 'request_challenge',
        targetDeviceId: 'desktop-5070ti',
        clientName: 'iPad Air',
        clientPlatform: 'ipados',
      }),
    );
    const badChallenge = await nextMessage(clientWs);
    assert.equal(badChallenge.type, 'challenge');

    const wrongVerifier = crypto
      .createHash('sha256')
      .update(`${badChallenge.authSalt}:wrong-pass`)
      .digest('hex');
    clientWs.send(
      JSON.stringify({
        type: 'connect_session',
        sessionId: badChallenge.sessionId,
        targetDeviceId: 'desktop-5070ti',
        proof: computeAuthProof(wrongVerifier, badChallenge.nonce),
      }),
    );
    const failReply = await nextMessage(clientWs);
    assert.equal(failReply.type, 'error');
    assert.equal(failReply.code, 'AUTH_FAILED');

    // 3. Client 正确密码鉴权 -> 双方收到 session_ready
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
        preferences: { targetFps: 60, preferredCodec: 'h264' },
      }),
    );

    const [clientReady, hostReady] = await Promise.all([clientReadyP, hostReadyP]);
    assert.equal(clientReady.type, 'session_ready');
    assert.equal(clientReady.role, 'client');
    assert.equal(hostReady.type, 'session_ready');
    assert.equal(hostReady.role, 'host');
    assert.equal(hostReady.clientName, 'iPad Air');

    // 4. SDP Offer & Answer 转发
    const hostOfferP = nextMessage(hostWs);
    clientWs.send(
      JSON.stringify({
        type: 'webrtc_offer',
        sessionId: challenge.sessionId,
        sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n',
      }),
    );
    const forwardedOffer = await hostOfferP;
    assert.equal(forwardedOffer.type, 'webrtc_offer');

    const clientAnswerP = nextMessage(clientWs);
    hostWs.send(
      JSON.stringify({
        type: 'webrtc_answer',
        sessionId: challenge.sessionId,
        sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n',
      }),
    );
    const forwardedAnswer = await clientAnswerP;
    assert.equal(forwardedAnswer.type, 'webrtc_answer');
  } finally {
    hostWs.close();
    clientWs.close();
    await server.close();
  }
});
