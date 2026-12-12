/*
 * SecureStorage.ets —— `plugins.it_nomads.com/flutter_secure_storage` 通道的原生鸿蒙实现
 *
 * 为什么需要：flutter_secure_storage 没有发布 ohos 平台实现，Dart 侧直接调用
 * 这个 method channel 会抛 `Unsupported operation: unsupported_platform`。
 * 这个异常在启动阶段是致命的 —— 它会让「模型 Key / 凭据」整条链路不可用，
 * 表现为 App 卡在「初始化失败」，而且 Key 无法持久化（Bot 用不了模型）。
 *
 * 所以：在原生层把这套协议补齐，Dart 工程一行不用动。
 *
 * 协议（flutter_secure_storage 9.x，对齐 Android 的 FlutterSecureStoragePlugin）：
 *   read        ({"key": k, "options"?})  → String?
 *   write       ({"key": k, "value": v})  → null
 *   delete      ({"key": k})              → null
 *   deleteAll   ({})                      → null
 *   readAll     ({})                      → Map<String, String>
 *   containsKey ({"key": k})              → bool
 *
 * 存储：应用私有目录下的独立 JSON 文件（与 shared_preferences 分开，避免混用）。
 */

import { MethodChannel, MethodCall, MethodResult } from '@ohos/flutter_ohos';
import { BinaryMessenger } from '@ohos/flutter_ohos';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'DshSecureStorage';
const DOMAIN = 0x0001;

interface SecureStoreShape {
  values: Record<string, string>;
}

export class SecureStorage {
  private ctx: common.UIAbilityContext;
  private storePath: string;
  private cache: Map<string, string> = new Map<string, string>();

  constructor(ctx: common.UIAbilityContext, messenger: BinaryMessenger) {
    this.ctx = ctx;
    this.storePath = `${ctx.filesDir}/secure_storage.json`;
    this.load();
    new MethodChannel(messenger, 'plugins.it_nomads.com/flutter_secure_storage')
      .setMethodCallHandler({
        onMethodCall: (call: MethodCall, result: MethodResult): void => {
          this.handle(call, result);
        },
      });
    hilog.info(DOMAIN, TAG, 'flutter_secure_storage 通道已注册（原生存储）');
  }

  private load(): void {
    try {
      const st = fileIo.statSync(this.storePath);
      if (st.size > 0) {
        const f = fileIo.openSync(this.storePath, fileIo.OpenMode.READ_ONLY);
        const buf = new ArrayBuffer(st.size);
        fileIo.readSync(f.fd, buf);
        fileIo.closeSync(f);
        const parsed = JSON.parse(String.fromCharCode(...new Uint8Array(buf))) as SecureStoreShape;
        const m = new Map<string, string>();
        const raw = parsed.values;
        if (raw !== undefined && raw !== null) {
          for (const k of Object.keys(raw)) {
            m.set(k, raw[k] as string);
          }
        }
        this.cache = m;
      }
    } catch (e) {
      this.cache = new Map<string, string>();
    }
    hilog.info(DOMAIN, TAG, 'load: %{public}d 条凭据', this.cache.size);
  }

  private flush(): void {
    try {
      const out: Record<string, string> = {};
      this.cache.forEach((v: string, k: string) => {
        out[k] = v;
      });
      const f = fileIo.openSync(this.storePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      const shape: SecureStoreShape = { values: out };
      fileIo.writeSync(f.fd, JSON.stringify(shape));
      fileIo.closeSync(f);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'flush 失败: %{public}s', `${e}`);
    }
  }

  private handle(call: MethodCall, result: MethodResult): void {
    try {
      const args = call.args as Record<string, Object> | null;
      const key = args?.['key'] as string;
      switch (call.method) {
        case 'read': {
          const v = this.cache.get(key);
          result.success(v !== undefined ? v : null);
          return;
        }
        case 'write': {
          const value = args?.['value'] as string;
          if (key !== undefined && key !== null) {
            this.cache.set(key, value !== undefined && value !== null ? value : '');
            this.flush();
          }
          result.success(null);
          return;
        }
        case 'delete': {
          if (key !== undefined && key !== null) {
            this.cache.delete(key);
            this.flush();
          }
          result.success(null);
          return;
        }
        case 'deleteAll': {
          this.cache.clear();
          this.flush();
          result.success(null);
          return;
        }
        case 'readAll': {
          const out = new Map<string, string>();
          this.cache.forEach((v: string, k: string) => {
            out.set(k, v);
          });
          result.success(out);
          return;
        }
        case 'containsKey': {
          result.success(this.cache.has(key));
          return;
        }
        default: {
          // 9.x 还有 isProtectedDataAvailable 等可选方法，不实现也不算错
          result.success(null);
          return;
        }
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, '处理失败: %{public}s', `${e}`);
      result.error('SECURE_STORAGE_FAILED', `${e}`, null);
    }
  }
}
