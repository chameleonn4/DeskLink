import crypto from 'node:crypto';
import http from 'node:http';
import { WebSocketServer, WebSocket } from 'ws';

/**
 * 构建 ICE 服务器配置（支持公网 STUN + 可选自建 coturn TURN 中继）
 */
export function buildIceServers(env = process.env) {
  const stunRaw = env.STUN_URLS || 'stun:stun.l.google.com:19302,stun:stun.miwifi.com:3478';
  const iceServers = stunRaw
    .split(',')
    .map((u) => u.trim())
    .filter(Boolean)
    .map((url) => ({ urls: [url] }));

  if (env.TURN_URL && env.TURN_USERNAME && env.TURN_CREDENTIAL) {
    iceServers.push({
      urls: env.TURN_URL.split(',').map((u) => u.trim()).filter(Boolean),
      username: env.TURN_USERNAME,
      credential: env.TURN_CREDENTIAL,
    });
  }
  return iceServers;
}

/**
 * 计算 HMAC-SHA256 鉴权证明
 */
export function computeAuthProof(authVerifierHex, nonceHex) {
  return crypto
    .createHmac('sha256', Buffer.from(authVerifierHex, 'hex'))
    .update(nonceHex)
    .digest('hex');
}

function safeEqualHex(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false;
  const bufA = Buffer.from(a, 'utf8');
  const bufB = Buffer.from(b, 'utf8');
  if (bufA.length !== bufB.length) return false;
  return crypto.timingSafeEqual(bufA, bufB);
}

function sendJson(ws, payload) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(payload));
  }
}

/**
 * 创建可嵌入、可测试的 DeskLink 信令服务器实例
 */
export function createSignalingServer(options = {}) {
  const iceServers = options.iceServers || buildIceServers();
  const hosts = new Map(); // deviceId -> { ws, deviceId, deviceName, authSalt, authVerifier, capabilities, localAddresses, lastSeen }
  const sessions = new Map(); // sessionId -> { sessionId, targetDeviceId, clientWs, hostWs, nonce, authenticated, createdAt, clientName, clientPlatform }

  const httpServer = http.createServer((req, res) => {
    if (req.url === '/health') {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(
        JSON.stringify({
          status: 'ok',
          onlineHosts: hosts.size,
          activeSessions: sessions.size,
          uptimeSec: Math.floor(process.uptime()),
        }),
      );
      return;
    }
    res.writeHead(404, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ error: 'Not Found' }));
  });

  const wss = new WebSocketServer({ server: httpServer, path: '/ws' });

  wss.on('connection', (ws) => {
    ws.isAlive = true;
    ws.meta = { role: 'unknown', deviceId: null, sessionIds: new Set() };

    ws.on('pong', () => {
      ws.isAlive = true;
    });

    ws.on('message', (raw) => {
      let msg;
      try {
        msg = JSON.parse(raw.toString('utf8'));
      } catch {
        sendJson(ws, { type: 'error', code: 'INVALID_JSON', message: '消息必须为合法 JSON' });
        return;
      }

      if (!msg || typeof msg.type !== 'string') {
        sendJson(ws, { type: 'error', code: 'INVALID_MESSAGE', message: '缺少消息类型 type' });
        return;
      }

      switch (msg.type) {
        case 'ping':
          sendJson(ws, { type: 'pong', ts: msg.ts || Date.now() });
          break;

        case 'register_host':
          handleRegisterHost(ws, msg);
          break;

        case 'list_hosts':
          handleListHosts(ws);
          break;

        case 'request_challenge':
          handleRequestChallenge(ws, msg);
          break;

        case 'connect_session':
          handleConnectSession(ws, msg);
          break;

        case 'webrtc_offer':
        case 'webrtc_answer':
        case 'ice_candidate':
          handleWebRtcForward(ws, msg);
          break;

        default:
          sendJson(ws, { type: 'error', code: 'UNKNOWN_TYPE', message: `未知消息类型: ${msg.type}` });
      }
    });

    ws.on('close', () => {
      cleanupConnection(ws);
    });
  });

  function handleRegisterHost(ws, msg) {
    const { deviceId, deviceName, authSalt, authVerifier, capabilities, localAddresses } = msg;
    if (!deviceId || !authSalt || !authVerifier) {
      sendJson(ws, {
        type: 'error',
        code: 'INVALID_HOST_REGISTRATION',
        message: 'register_host 缺少 deviceId、authSalt 或 authVerifier',
      });
      return;
    }

    const existing = hosts.get(deviceId);
    if (existing && existing.ws !== ws) {
      try {
        existing.ws.close(4001, 'Replaced by new host connection');
      } catch {
        // ignore
      }
    }

    ws.meta.role = 'host';
    ws.meta.deviceId = deviceId;

    hosts.set(deviceId, {
      ws,
      deviceId,
      deviceName: deviceName || deviceId,
      authSalt,
      authVerifier,
      capabilities: capabilities || {},
      localAddresses: Array.isArray(localAddresses) ? localAddresses : [],
      lastSeen: Date.now(),
    });

    sendJson(ws, {
      type: 'host_registered',
      deviceId,
      iceServers,
    });
  }

  function handleListHosts(ws) {
    const list = Array.from(hosts.values()).map((h) => ({
      deviceId: h.deviceId,
      deviceName: h.deviceName,
      capabilities: h.capabilities,
      localAddresses: h.localAddresses,
      online: true,
    }));
    sendJson(ws, { type: 'host_list', hosts: list });
  }

  function handleRequestChallenge(ws, msg) {
    const { targetDeviceId, clientName, clientPlatform } = msg;
    const host = hosts.get(targetDeviceId);
    if (!host) {
      sendJson(ws, {
        type: 'error',
        code: 'HOST_OFFLINE',
        message: `目标设备 ${targetDeviceId || '(空)'} 当前不在线`,
      });
      return;
    }

    const sessionId = crypto.randomUUID();
    const nonce = crypto.randomBytes(16).toString('hex');

    ws.meta.role = 'client';
    ws.meta.sessionIds.add(sessionId);

    sessions.set(sessionId, {
      sessionId,
      targetDeviceId,
      clientWs: ws,
      hostWs: host.ws,
      nonce,
      authenticated: false,
      createdAt: Date.now(),
      clientName: clientName || 'Unknown Client',
      clientPlatform: clientPlatform || 'unknown',
    });

    sendJson(ws, {
      type: 'challenge',
      sessionId,
      targetDeviceId,
      authSalt: host.authSalt,
      nonce,
      deviceName: host.deviceName,
      capabilities: host.capabilities,
      iceServers,
    });
  }

  function handleConnectSession(ws, msg) {
    const { sessionId, targetDeviceId, proof, preferences } = msg;
    const session = sessions.get(sessionId);
    if (!session || session.clientWs !== ws || session.targetDeviceId !== targetDeviceId) {
      sendJson(ws, { type: 'error', code: 'INVALID_SESSION', message: '会话无效或已过期' });
      return;
    }

    const host = hosts.get(targetDeviceId);
    if (!host) {
      sessions.delete(sessionId);
      sendJson(ws, { type: 'error', code: 'HOST_OFFLINE', message: '目标设备已离线' });
      return;
    }

    const expectedProof = computeAuthProof(host.authVerifier, session.nonce);
    if (!safeEqualHex(proof, expectedProof)) {
      sessions.delete(sessionId);
      sendJson(ws, { type: 'error', code: 'AUTH_FAILED', message: '访问密码校验失败' });
      return;
    }

    session.authenticated = true;
    session.hostWs = host.ws;
    host.ws.meta.sessionIds.add(sessionId);

    sendJson(ws, {
      type: 'session_ready',
      sessionId,
      role: 'client',
      iceServers,
    });

    sendJson(host.ws, {
      type: 'session_ready',
      sessionId,
      role: 'host',
      clientName: session.clientName,
      clientPlatform: session.clientPlatform,
      preferences: preferences || {},
      iceServers,
    });
  }

  function handleWebRtcForward(ws, msg) {
    const { sessionId } = msg;
    const session = sessions.get(sessionId);
    if (!session || !session.authenticated) {
      sendJson(ws, { type: 'error', code: 'UNAUTHORIZED_SESSION', message: '会话未认证或不存在' });
      return;
    }

    if (ws === session.clientWs) {
      sendJson(session.hostWs, msg);
    } else if (ws === session.hostWs) {
      sendJson(session.clientWs, msg);
    } else {
      sendJson(ws, { type: 'error', code: 'FORBIDDEN', message: '无权向该会话发送信令' });
    }
  }

  function cleanupConnection(ws) {
    if (ws.meta.role === 'host' && ws.meta.deviceId) {
      const current = hosts.get(ws.meta.deviceId);
      if (current && current.ws === ws) {
        hosts.delete(ws.meta.deviceId);
      }
    }

    for (const sid of ws.meta.sessionIds) {
      const session = sessions.get(sid);
      if (!session) continue;
      const peer = ws === session.clientWs ? session.hostWs : session.clientWs;
      sendJson(peer, {
        type: 'peer_disconnected',
        sessionId: sid,
      });
      sessions.delete(sid);
    }
  }

  // 心跳保活定时器
  const heartbeatInterval = setInterval(() => {
    for (const client of wss.clients) {
      if (client.isAlive === false) {
        client.terminate();
        continue;
      }
      client.isAlive = false;
      client.ping();
    }
  }, 30000);

  // 清理超过 60s 未完成认证的半开会话
  const sessionGcInterval = setInterval(() => {
    const now = Date.now();
    for (const [sid, session] of sessions.entries()) {
      if (!session.authenticated && now - session.createdAt > 60000) {
        sessions.delete(sid);
      }
    }
  }, 15000);

  return {
    httpServer,
    wss,
    listen(port = 19821, host = '0.0.0.0') {
      return new Promise((resolve) => {
        httpServer.listen(port, host, () => resolve(httpServer.address()));
      });
    },
    close() {
      clearInterval(heartbeatInterval);
      clearInterval(sessionGcInterval);
      return new Promise((resolve) => {
        wss.close(() => httpServer.close(() => resolve()));
      });
    },
  };
}

// 直接运行入口
const isDirectRun =
  process.argv[1] && import.meta.url === new URL(`file:///${process.argv[1].replace(/\\/g, '/')}`).href;

if (isDirectRun) {
  const port = Number(process.env.PORT || 19821);
  const host = process.env.HOST || '0.0.0.0';
  const server = createSignalingServer();
  server.listen(port, host).then(() => {
    console.log(`[DeskLink Signaling] listening on ws://${host}:${port}/ws (health: /health)`);
  });
}
