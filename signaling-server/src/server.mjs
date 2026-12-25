import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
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

function hashPassword(password, saltHex = crypto.randomBytes(16).toString('hex')) {
  const derived = crypto.scryptSync(password, saltHex, 32).toString('hex');
  return `${saltHex}:${derived}`;
}

function verifyPassword(password, stored) {
  const [saltHex, hashHex] = (stored || '').split(':');
  if (!saltHex || !hashHex) return false;
  const derived = crypto.scryptSync(password, saltHex, 32).toString('hex');
  return safeEqualHex(derived, hashHex);
}

function sendJson(ws, payload) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(payload));
  }
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let body = '';
    req.on('data', (chunk) => {
      body += chunk.toString('utf8');
      if (body.length > 1024 * 1024) reject(new Error('Body too large'));
    });
    req.on('end', () => {
      try {
        resolve(body ? JSON.parse(body) : {});
      } catch (e) {
        reject(e);
      }
    });
    req.on('error', reject);
  });
}

/**
 * 轻量账号与设备持久化存储（零外部数据库依赖）
 */
class AccountStore {
  constructor(filePath) {
    this.filePath = filePath;
    this.tokenSecret = crypto.randomBytes(32);
    this.users = new Map(); // username(lowercase) -> { accountId, username, displayName, passwordHash, devices: Map<deviceId, DeviceRecord> }
    this._load();
  }

  _load() {
    if (!this.filePath || !fs.existsSync(this.filePath)) return;
    try {
      const raw = JSON.parse(fs.readFileSync(this.filePath, 'utf8'));
      if (raw.tokenSecretHex) {
        this.tokenSecret = Buffer.from(raw.tokenSecretHex, 'hex');
      }
      for (const u of raw.users || []) {
        const devices = new Map();
        for (const d of u.devices || []) {
          devices.set(d.deviceId, d);
        }
        this.users.set(u.username.toLowerCase(), {
          accountId: u.accountId,
          username: u.username,
          displayName: u.displayName || u.username,
          passwordHash: u.passwordHash,
          devices,
        });
      }
    } catch {
      // ignore corrupted store
    }
  }

  _save() {
    if (!this.filePath) return;
    try {
      const dir = path.dirname(this.filePath);
      fs.mkdirSync(dir, { recursive: true });
      const data = {
        tokenSecretHex: this.tokenSecret.toString('hex'),
        users: Array.from(this.users.values()).map((u) => ({
          accountId: u.accountId,
          username: u.username,
          displayName: u.displayName,
          passwordHash: u.passwordHash,
          devices: Array.from(u.devices.values()),
        })),
      };
      fs.writeFileSync(this.filePath, JSON.stringify(data, null, 2), 'utf8');
    } catch {
      // ignore save errors
    }
  }

  register(username, password, displayName) {
    const key = String(username || '').trim().toLowerCase();
    if (!key || key.length < 2) throw new Error('账号名至少需要 2 个字符');
    if (!password || String(password).length < 4) throw new Error('密码至少需要 4 位');
    if (this.users.has(key)) throw new Error('该账号已存在，请直接登录');

    const user = {
      accountId: crypto.randomUUID(),
      username: String(username).trim(),
      displayName: String(displayName || username).trim(),
      passwordHash: hashPassword(String(password)),
      devices: new Map(),
    };
    this.users.set(key, user);
    this._save();
    return user;
  }

  login(username, password) {
    const key = String(username || '').trim().toLowerCase();
    const user = this.users.get(key);
    if (!user || !verifyPassword(String(password || ''), user.passwordHash)) {
      throw new Error('账号或密码错误');
    }
    return user;
  }

  findByAccountId(accountId) {
    for (const u of this.users.values()) {
      if (u.accountId === accountId) return u;
    }
    return null;
  }

  issueToken(user) {
    const payload = Buffer.from(
      JSON.stringify({
        accountId: user.accountId,
        username: user.username,
        iat: Date.now(),
      }),
    ).toString('base64url');
    const sig = crypto
      .createHmac('sha256', this.tokenSecret)
      .update(payload)
      .digest('base64url');
    return `${payload}.${sig}`;
  }

  verifyToken(token) {
    if (!token || typeof token !== 'string') return null;
    const parts = token.split('.');
    if (parts.length !== 2) return null;
    const [payload, sig] = parts;
    const expected = crypto
      .createHmac('sha256', this.tokenSecret)
      .update(payload)
      .digest('base64url');
    if (!safeEqualHex(sig, expected)) return null;
    try {
      const parsed = JSON.parse(Buffer.from(payload, 'base64url').toString('utf8'));
      return this.findByAccountId(parsed.accountId);
    } catch {
      return null;
    }
  }

  upsertDevice(accountId, deviceRecord) {
    const user = this.findByAccountId(accountId);
    if (!user) return;
    const prev = user.devices.get(deviceRecord.deviceId) || {};
    user.devices.set(deviceRecord.deviceId, {
      ...prev,
      ...deviceRecord,
      lastSeenAt: Date.now(),
    });
    this._save();
  }
}

/**
 * 创建可嵌入、可测试的 DeskLink 账号与信令服务器实例
 */
export function createSignalingServer(options = {}) {
  const iceServers = options.iceServers || buildIceServers();
  const store = new AccountStore(options.storePath || null);

  // 在线被控端: deviceId -> { ws, deviceId, deviceName, deviceCategory, platform, accountId, authSalt, authVerifier, capabilities, localAddresses, directPort, lastSeen }
  const hosts = new Map();
  // 在线账号客户端订阅者: accountId -> Set<ws>
  const accountSubscribers = new Map();
  // 会话: sessionId -> { sessionId, targetDeviceId, clientWs, hostWs, nonce, authenticated, createdAt, clientName, clientPlatform }
  const sessions = new Map();

  function buildAccountDeviceSnapshot(accountId) {
    const user = store.findByAccountId(accountId);
    if (!user) return [];
    const list = [];
    for (const rec of user.devices.values()) {
      const liveHost = hosts.get(rec.deviceId);
      const isOnline = Boolean(
        liveHost &&
          liveHost.accountId === accountId &&
          liveHost.ws.readyState === WebSocket.OPEN,
      );
      // 也检查该设备是否作为控制端当前在线
      let clientOnline = false;
      const subs = accountSubscribers.get(accountId);
      if (subs) {
        for (const ws of subs) {
          if (ws.meta?.deviceId === rec.deviceId && ws.readyState === WebSocket.OPEN) {
            clientOnline = true;
            break;
          }
        }
      }
      list.push({
        deviceId: rec.deviceId,
        deviceName: liveHost?.deviceName || rec.deviceName || rec.deviceId,
        category: liveHost?.deviceCategory || rec.category || 'computer', // 'computer' | 'mobile'
        platform: liveHost?.platform || rec.platform || 'windows',
        canHost: Boolean(rec.canHost || liveHost),
        online: isOnline || clientOnline,
        hostOnline: isOnline,
        capabilities: liveHost?.capabilities || rec.capabilities || {},
        localAddresses: liveHost?.localAddresses || rec.localAddresses || [],
        directPort: liveHost?.directPort || rec.directPort || 19820,
        lastSeenAt: rec.lastSeenAt || Date.now(),
      });
    }
    list.sort((a, b) => Number(b.hostOnline) - Number(a.hostOnline) || a.deviceName.localeCompare(b.deviceName));
    return list;
  }

  function broadcastAccountDevices(accountId) {
    if (!accountId) return;
    const subs = accountSubscribers.get(accountId);
    if (!subs || subs.size === 0) return;
    const devices = buildAccountDeviceSnapshot(accountId);
    const payload = { type: 'account_devices', devices };
    for (const ws of subs) {
      sendJson(ws, payload);
    }
  }

  const httpServer = http.createServer(async (req, res) => {
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');

    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }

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

    if (req.method === 'POST' && req.url === '/api/auth/register') {
      try {
        const body = await readJsonBody(req);
        const user = store.register(body.username, body.password, body.displayName);
        const token = store.issueToken(user);
        res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end(
          JSON.stringify({
            accountId: user.accountId,
            username: user.username,
            displayName: user.displayName,
            token,
          }),
        );
      } catch (e) {
        res.writeHead(400, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ error: e.message }));
      }
      return;
    }

    if (req.method === 'POST' && req.url === '/api/auth/login') {
      try {
        const body = await readJsonBody(req);
        const user = store.login(body.username, body.password);
        const token = store.issueToken(user);
        res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end(
          JSON.stringify({
            accountId: user.accountId,
            username: user.username,
            displayName: user.displayName,
            token,
          }),
        );
      } catch (e) {
        res.writeHead(401, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ error: e.message }));
      }
      return;
    }

    if (req.method === 'GET' && req.url === '/api/devices') {
      const auth = req.headers.authorization || '';
      const token = auth.startsWith('Bearer ') ? auth.slice(7) : '';
      const user = store.verifyToken(token);
      if (!user) {
        res.writeHead(401, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ error: '登录态无效或已过期' }));
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ devices: buildAccountDeviceSnapshot(user.accountId) }));
      return;
    }

    res.writeHead(404, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ error: 'Not Found' }));
  });

  const wss = new WebSocketServer({ server: httpServer, path: '/ws' });

  wss.on('connection', (ws) => {
    ws.isAlive = true;
    ws.meta = { role: 'unknown', deviceId: null, accountId: null, sessionIds: new Set() };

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
        case 'account_login':
          handleAccountWsAuth(ws, msg);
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
        case 'connect_account_device':
          handleConnectAccountDevice(ws, msg);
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

  /**
   * 客户端通过账号 Token 登录并订阅该账号下的全部设备实时上下线状态
   */
  function handleAccountWsAuth(ws, msg) {
    const user = store.verifyToken(msg.token);
    if (!user) {
      sendJson(ws, { type: 'error', code: 'INVALID_TOKEN', message: '账号登录已过期，请重新登录' });
      return;
    }

    ws.meta.role = 'client';
    ws.meta.accountId = user.accountId;
    ws.meta.deviceId = msg.deviceId || null;

    if (!accountSubscribers.has(user.accountId)) {
      accountSubscribers.set(user.accountId, new Set());
    }
    accountSubscribers.get(user.accountId).add(ws);

    // 若客户端携带自身设备信息（如笔记本、iPad Air、iPhone），也自动登记到账号“全部设备”清单
    if (msg.deviceId && msg.deviceName) {
      store.upsertDevice(user.accountId, {
        deviceId: msg.deviceId,
        deviceName: msg.deviceName,
        category: msg.category || 'mobile',
        platform: msg.platform || 'unknown',
        canHost: Boolean(msg.canHost),
      });
    }

    sendJson(ws, {
      type: 'account_authenticated',
      accountId: user.accountId,
      username: user.username,
      displayName: user.displayName,
      devices: buildAccountDeviceSnapshot(user.accountId),
      iceServers,
    });
    broadcastAccountDevices(user.accountId);
  }

  function handleRegisterHost(ws, msg) {
    const {
      deviceId,
      deviceName,
      authSalt,
      authVerifier,
      capabilities,
      localAddresses,
      directPort,
      accountToken,
      platform,
    } = msg;
    if (!deviceId || !authSalt || !authVerifier) {
      sendJson(ws, {
        type: 'error',
        code: 'INVALID_HOST_REGISTRATION',
        message: 'register_host 缺少 deviceId、authSalt 或 authVerifier',
      });
      return;
    }

    let accountId = null;
    if (accountToken) {
      const user = store.verifyToken(accountToken);
      if (user) {
        accountId = user.accountId;
      }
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
    ws.meta.accountId = accountId;

    hosts.set(deviceId, {
      ws,
      deviceId,
      deviceName: deviceName || deviceId,
      deviceCategory: 'computer',
      platform: platform || 'windows',
      accountId,
      authSalt,
      authVerifier,
      capabilities: capabilities || {},
      localAddresses: Array.isArray(localAddresses) ? localAddresses : [],
      directPort: Number(directPort || 19820),
      lastSeen: Date.now(),
    });

    if (accountId) {
      store.upsertDevice(accountId, {
        deviceId,
        deviceName: deviceName || deviceId,
        category: 'computer',
        platform: platform || 'windows',
        canHost: true,
        capabilities: capabilities || {},
        localAddresses: Array.isArray(localAddresses) ? localAddresses : [],
        directPort: Number(directPort || 19820),
      });
      broadcastAccountDevices(accountId);
    }

    sendJson(ws, {
      type: 'host_registered',
      deviceId,
      accountId,
      iceServers,
    });
  }

  /**
   * 同账号免密一键建连：只要 Client 与 Host 归属同一已认证账号，直接建立加密 WebRTC 会话
   */
  function handleConnectAccountDevice(ws, msg) {
    const user = msg.token ? store.verifyToken(msg.token) : store.findByAccountId(ws.meta.accountId);
    if (!user) {
      sendJson(ws, { type: 'error', code: 'UNAUTHORIZED', message: '请先登录账号' });
      return;
    }

    const targetDeviceId = msg.targetDeviceId;
    const host = hosts.get(targetDeviceId);
    if (!host || host.ws.readyState !== WebSocket.OPEN) {
      sendJson(ws, { type: 'error', code: 'HOST_OFFLINE', message: '目标电脑当前不在线' });
      return;
    }
    if (!host.accountId || host.accountId !== user.accountId) {
      sendJson(ws, { type: 'error', code: 'FORBIDDEN', message: '目标设备不属于当前登录账号' });
      return;
    }

    const sessionId = crypto.randomUUID();
    ws.meta.role = 'client';
    ws.meta.accountId = user.accountId;
    ws.meta.sessionIds.add(sessionId);
    host.ws.meta.sessionIds.add(sessionId);

    sessions.set(sessionId, {
      sessionId,
      targetDeviceId,
      clientWs: ws,
      hostWs: host.ws,
      nonce: '',
      authenticated: true,
      createdAt: Date.now(),
      clientName: msg.clientName || user.displayName,
      clientPlatform: msg.clientPlatform || 'unknown',
    });

    sendJson(ws, {
      type: 'session_ready',
      sessionId,
      role: 'client',
      deviceName: host.deviceName,
      capabilities: host.capabilities,
      iceServers,
    });

    sendJson(host.ws, {
      type: 'session_ready',
      sessionId,
      role: 'host',
      clientName: msg.clientName || user.displayName,
      clientPlatform: msg.clientPlatform || 'unknown',
      preferences: msg.preferences || {},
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
    const accId = ws.meta.accountId;

    if (ws.meta.role === 'host' && ws.meta.deviceId) {
      const current = hosts.get(ws.meta.deviceId);
      if (current && current.ws === ws) {
        hosts.delete(ws.meta.deviceId);
      }
    }

    if (accId && accountSubscribers.has(accId)) {
      accountSubscribers.get(accId).delete(ws);
      if (accountSubscribers.get(accId).size === 0) {
        accountSubscribers.delete(accId);
      }
    }

    if (accId) {
      broadcastAccountDevices(accId);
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

const isDirectRun =
  process.argv[1] && import.meta.url === new URL(`file:///${process.argv[1].replace(/\\/g, '/')}`).href;

if (isDirectRun) {
  const port = Number(process.env.PORT || 19821);
  const host = process.env.HOST || '0.0.0.0';
  const storePath = process.env.ACCOUNT_STORE_PATH || path.join(process.cwd(), 'data', 'accounts.json');
  const server = createSignalingServer({ storePath });
  server.listen(port, host).then(() => {
    console.log(`[DeskLink Account & Signaling] listening on http://${host}:${port} (ws: /ws)`);
  });
}
