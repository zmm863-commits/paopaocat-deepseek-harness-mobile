'use strict';
/*
 * 鸿蒙（jitless）用的 undici 替代实现。
 *
 * 为什么必须有它：undici 8 在**第一次发请求时**会 `new WebAssembly.Module(llhttp)`
 * 来解析 HTTP 响应（lib/dispatcher/client-h1.js:100，且那一行**没有 try/catch**）。
 * 鸿蒙的 W^X 策略让 libnode 只能以 `--jitless` 跑，`WebAssembly` 直接是 undefined
 * → 抛错 → 整个 node 进程 abort → Flutter App 一起闪退。
 * 所以凡是走 node 的网络（Bot 页的模型调用、ACP 会话）都会在"发第一条消息"时崩。
 *
 * 这个文件用 node 自带的 `node:http` / `node:https` 重新实现 DSH 真正用到的那部分
 * undici 接口（fetch / request / Agent / Pool / ProxyAgent / 全局 dispatcher），
 * 全程不碰 WebAssembly。
 *
 * 只导出 DSH 会用到的名字；语义按 WHATWG fetch 来，够用即可，别扩张。
 */

process.stderr.write('[undici-shim] 已接管（node:http 版 fetch，无 WebAssembly）\n');

const http = require('node:http');
const https = require('node:https');
const { Readable } = require('node:stream');

/* ── Dispatcher 家族：只保留参数，实际连接交给 http(s) ───────────────── */

class Dispatcher {
  constructor(opts) { this.options = opts || {}; }
  dispatch() { throw new Error('dsh-undici-shim: 不支持直接 dispatch()'); }
  close() { return Promise.resolve(); }
  destroy() { return Promise.resolve(); }
}

class Agent extends Dispatcher {}
class Pool extends Dispatcher {}
class Client extends Dispatcher {}
class RetryAgent extends Dispatcher {}

/** 代理：CONNECT 隧道后把 socket 交给 http(s).request。 */
class ProxyAgent extends Dispatcher {
  constructor(uri, opts) {
    super(opts);
    this.uri = typeof uri === 'string' ? uri : String(uri && uri.uri ? uri.uri : uri);
    this.proxy = new URL(this.uri);
  }
}

let globalDispatcher = new Agent();
const getGlobalDispatcher = () => globalDispatcher;
const setGlobalDispatcher = (d) => { globalDispatcher = d || new Agent(); };

/* ── 工具 ─────────────────────────────────────────────────────────── */

function normalizeHeaders(h) {
  const out = {};
  if (!h) return out;
  if (typeof h.forEach === 'function' && typeof h.get === 'function') {
    h.forEach((v, k) => { out[k] = v; });
    return out;
  }
  if (Array.isArray(h)) {
    for (const pair of h) if (pair && pair.length >= 2) out[String(pair[0])] = String(pair[1]);
    return out;
  }
  for (const k of Object.keys(h)) {
    if (h[k] === undefined || h[k] === null) continue;
    out[k] = String(h[k]);
  }
  return out;
}

function hasHeader(h, name) {
  const want = name.toLowerCase();
  return Object.keys(h).some((k) => k.toLowerCase() === want);
}

function toWebStream(nodeStream) {
  if (typeof ReadableStream === 'undefined') {
    // 极端回退：没有 Web Streams 就把 IncomingMessage 当 async iterable 用。
    return null;
  }
  return new ReadableStream({
    start(controller) {
      nodeStream.on('data', (chunk) => {
        controller.enqueue(new Uint8Array(chunk));
      });
      nodeStream.on('end', () => {
        try { controller.close(); } catch (_) {}
      });
      nodeStream.on('error', (err) => {
        try { controller.error(err); } catch (_) {}
      });
    },
    cancel() {
      nodeStream.destroy();
    },
  });
}

function bodyToBuffer(body) {
  if (body === undefined || body === null) return null;
  if (typeof body === 'string') return Buffer.from(body);
  if (Buffer.isBuffer(body)) return body;
  if (body instanceof Uint8Array) return Buffer.from(body.buffer, body.byteOffset, body.byteLength);
  if (typeof body === 'object' && typeof body.pipe === 'function') return body; // stream
  if (typeof body === 'object' && typeof body.getReader === 'function') {
    // Web ReadableStream → Node Readable
    return Readable.fromWeb(body);
  }
  if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
    return Buffer.from(body.toString());
  }
  try { return Buffer.from(JSON.stringify(body)); } catch (_) { return Buffer.from(String(body)); }
}

/** 经代理建立 CONNECT 隧道，返回 socket。 */
function connectViaProxy(proxy, targetHost, targetPort, signal) {
  return new Promise((resolve, reject) => {
    const proxyIsTls = proxy.protocol === 'https:';
    const mod = proxyIsTls ? https : http;
    const headers = {};
    if (proxy.username || proxy.password) {
      const cred = `${decodeURIComponent(proxy.username)}:${decodeURIComponent(proxy.password)}`;
      headers['Proxy-Authorization'] = 'Basic ' + Buffer.from(cred).toString('base64');
    }
    const req = mod.request({
      host: proxy.hostname,
      port: proxy.port || (proxyIsTls ? 443 : 80),
      method: 'CONNECT',
      path: `${targetHost}:${targetPort}`,
      headers,
      agent: false,
      timeout: 0,
    });
    if (signal) {
      if (signal.aborted) { req.destroy(new Error('aborted')); return; }
      signal.addEventListener('abort', () => req.destroy(new Error('aborted')), { once: true });
    }
    req.on('connect', (res, socket) => {
      if (res.statusCode !== 200) {
        socket.destroy();
        reject(new Error(`代理 CONNECT 失败：HTTP ${res.statusCode}`));
        return;
      }
      resolve(socket);
    });
    req.on('error', reject);
    req.end();
  });
}

/* ── 核心：把一次请求发出去，返回 node 的 IncomingMessage ─────────────── */

async function rawRequest(urlStr, init) {
  const opts = init || {};
  const url = new URL(String(urlStr));
  const isTls = url.protocol === 'https:';
  const mod = isTls ? https : http;
  const headers = normalizeHeaders(opts.headers);
  const dispatcher = opts.dispatcher || globalDispatcher;
  const body = bodyToBuffer(opts.body);

  const payload = body;
  if (payload && Buffer.isBuffer(payload) && !hasHeader(headers, 'content-length')) {
    headers['content-length'] = String(payload.length);
  }

  const reqOptions = {
    hostname: url.hostname,
    port: url.port || (isTls ? 443 : 80),
    path: `${url.pathname}${url.search}`,
    method: (opts.method || 'GET').toUpperCase(),
    headers,
  };

  if (dispatcher instanceof ProxyAgent) {
    const socket = await connectViaProxy(dispatcher.proxy, url.hostname, reqOptions.port, opts.signal);
    reqOptions.createConnection = () => socket;
    reqOptions.agent = false;
  }

  const res = await new Promise((resolve, reject) => {
    const req = mod.request(reqOptions, resolve);
    req.on('error', reject);
    if (opts.signal) {
      const onAbort = () => {
        const err = new Error('The operation was aborted');
        err.name = 'AbortError';
        req.destroy(err);
      };
      if (opts.signal.aborted) onAbort();
      else opts.signal.addEventListener('abort', onAbort, { once: true });
    }
    if (payload) {
      if (typeof payload.pipe === 'function') payload.pipe(req);
      else req.end(payload);
    } else {
      req.end();
    }
  });

  process.stderr.write(`[undici-shim] ${reqOptions.method} ${url.hostname}${reqOptions.path} -> ${res.statusCode}\n`);
  return { res };
}

/* ── fetch ────────────────────────────────────────────────────────── */

const MAX_REDIRECTS = 20;

async function fetchImpl(input, init) {
  const opts = Object.assign({}, init || {});
  const urlStr = typeof input === 'string' ? input : (input && input.url) || String(input);

  let current = urlStr;
  let redirects = 0;
  for (;;) {
    const { res } = await rawRequest(current, opts);
    const status = res.statusCode || 0;
    if (opts.redirect !== 'manual' && status >= 300 && status < 400 && res.headers.location) {
      redirects += 1;
      if (redirects > MAX_REDIRECTS) throw new Error('重定向次数过多');
      current = new URL(res.headers.location, current).toString();
      res.resume();
      // 303 或 301/302 + POST → 改成 GET，和 fetch 规范一致
      if (status === 303 || ((status === 301 || status === 302) && (opts.method || 'GET').toUpperCase() === 'POST')) {
        opts.method = 'GET';
        delete opts.body;
        if (opts.headers) {
          const h = normalizeHeaders(opts.headers);
          for (const k of Object.keys(h)) if (k.toLowerCase() === 'content-length' || k.toLowerCase() === 'content-type') delete h[k];
          opts.headers = h;
        }
      }
      continue;
    }

    const stream = toWebStream(res);
    const bodyInit = stream || Readable.toWeb(res);

    if (typeof Response === 'undefined') {
      // 没有全局 Response 就返回一个最小对象（老 node 兜底）。
      const buf = await new Promise((resolve, reject) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => resolve(Buffer.concat(chunks)));
        res.on('error', reject);
      });
      return {
        ok: status >= 200 && status < 300,
        status,
        statusText: res.statusMessage || '',
        headers: { get: (k) => res.headers[String(k).toLowerCase()] ?? null, forEach: (cb) => { for (const [k, v] of Object.entries(res.headers)) cb(v, k); } },
        async text() { return buf.toString('utf8'); },
        async json() { return JSON.parse(buf.toString('utf8')); },
        async arrayBuffer() { return buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength); },
      };
    }

    const response = new Response(bodyInit, {
      status,
      statusText: res.statusMessage || '',
      headers: normalizeHeaders(res.headers),
    });
    // 让重定向后的最终地址可见（fetch 规范里是 response.url）
    try {
      Object.defineProperty(response, 'url', { value: current, configurable: true });
    } catch (_) {}
    return response;
  }
}

/* ── undici 的低层 request()（DSH 里也有用到） ───────────────────────── */

async function request(urlStr, init) {
  const { res } = await rawRequest(urlStr, init);
  const stream = toWebStream(res) || Readable.toWeb(res);
  return {
    statusCode: res.statusCode || 0,
    status: res.statusCode || 0,
    headers: normalizeHeaders(res.headers),
    trailers: {},
    body: stream,
    opaque: null,
    context: {},
    async bodyText() {
      const chunks = [];
      for await (const c of res) chunks.push(c);
      return Buffer.concat(chunks).toString('utf8');
    },
    async bodyJson() {
      const chunks = [];
      for await (const c of res) chunks.push(c);
      return JSON.parse(Buffer.concat(chunks).toString('utf8'));
    },
    [Symbol.asyncIterator]() {
      return res[Symbol.asyncIterator]();
    },
  };
}

/* ── 其它零碎（DSH 代码里 import 了就别炸） ─────────────────────────── */

const interceptors = {
  redirect: () => (d) => d,
  retry: () => (d) => d,
  responseError: () => (d) => d,
};

class WebSocket {
  constructor() {
    throw new Error('dsh-undici-shim：鸿蒙 jitless 下不支持 undici 的 WebSocket');
  }
}

module.exports = {
  fetch: fetchImpl,
  request,
  stream: request,
  Agent,
  Pool,
  Client,
  Dispatcher,
  ProxyAgent,
  RetryAgent,
  getGlobalDispatcher,
  setGlobalDispatcher,
  interceptors,
  WebSocket,
  // 复用 node 自带的实现（它们不需要 WebAssembly）
  Headers: globalThis.Headers,
  Request: globalThis.Request,
  Response: globalThis.Response,
  FormData: globalThis.FormData,
  File: globalThis.File,
  Blob: globalThis.Blob,
  errors: {},
};
