// ESM 壳：DSH 里是 `await import("undici")`，所以必须有 ESM 入口。
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const impl = require('./index.cjs');

export const fetch = impl.fetch;
export const request = impl.request;
export const stream = impl.stream;
export const Agent = impl.Agent;
export const Pool = impl.Pool;
export const Client = impl.Client;
export const Dispatcher = impl.Dispatcher;
export const ProxyAgent = impl.ProxyAgent;
export const RetryAgent = impl.RetryAgent;
export const getGlobalDispatcher = impl.getGlobalDispatcher;
export const setGlobalDispatcher = impl.setGlobalDispatcher;
export const interceptors = impl.interceptors;
export const WebSocket = impl.WebSocket;
export const Headers = impl.Headers;
export const Request = impl.Request;
export const Response = impl.Response;
export const FormData = impl.FormData;
export const File = impl.File;
export const Blob = impl.Blob;
export const errors = impl.errors;
export default impl;
