/*
 * SharedPrefs.ets —— `plugins.flutter.io/shared_preferences` 通道的原生鸿蒙实现
 *
 * 为什么不用官方插件：shared_preferences 没有发布 ohos 平台实现，Dart 侧在鸿蒙上
 * 直调这个 method channel（真机日志已证实：getAll → MissingPluginException）。
 * 所以在原生层把这套协议补齐，Dart 工程一行不用动。
 *
 * 协议（对齐 Android 的 MethodChannelSharedPreferencesStore）：
 *   getAll     → Map<String, Object>   key → 原类型值（String/bool/int/List<String>/double）
 *   setString(key, value) / setBool / setInt / setDouble / setStringList → bool
 *   remove(key) → bool ; clear() → bool
 *
 * 存储：应用私有目录下的 JSON 文件。Android 的 SharedPreferences 是 xml，
 * 这里用 JSON 等价承载；key 直接原样存（Dart 侧 key 自带 "flutter." 前缀语义）。
 */

import { MethodChannel, MethodCall, MethodResult } from '@ohos/flutter_ohos';
import { BinaryMessenger } from '@ohos/flutter_ohos';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'DshSharedPrefs';
const DOMAIN = 0x0001;

interface StoreShape {
  values: Record<string, Object>;
}

export class SharedPrefs {
  private ctx: common.UIAbilityContext;
  private storePath: string;
  /** 2026-12-03 修：必须持有通道引用。原来写成 `new MethodChannel(...).setMethodCallHandler(...)`
   *  的链式调用，对象没人引用 → 被回收后 handler 失效 → 设置全都不落盘，
   *  而 Dart 侧还显示「已落盘」。DshNative 一直是保存引用的，所以那条通道正常救了这个坑还比较隐蔽。 */
  private channel: MethodChannel;
  private cache: Map<string, Object> = new Map<string, Object>();
  private dirty: boolean = false;

  constructor(ctx: common.UIAbilityContext, messenger: BinaryMessenger) {
    this.ctx = ctx;
    this.storePath = `${ctx.filesDir}/shared_prefs.json`;
    this.load();
    this.channel = new MethodChannel(messenger, 'plugins.flutter.io/shared_preferences');
    this.channel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        this.handle(call, result);
      },
    });
    hilog.info(DOMAIN, TAG, 'shared_preferences 通道已注册（原生存储）');
  }

  private load(): void {
    try {
      const st = fileIo.statSync(this.storePath);
      if (st.size > 0) {
        const f = fileIo.openSync(this.storePath, fileIo.OpenMode.READ_ONLY);
        const buf = new ArrayBuffer(st.size);
        fileIo.readSync(f.fd, buf);
        fileIo.closeSync(f);
        const parsed: StoreShape = JSON.parse(String.fromCharCode(...new Uint8Array(buf))) as StoreShape;
        const m = new Map<string, Object>();
        const raw = parsed.values ?? {} as Record<string, Object>;
        for (const k of Object.keys(raw)) {
          m.set(k, raw[k] as Object);
        }
        this.cache = m;
      }
    } catch (e) {
      this.cache = new Map<string, Object>();
    }
    hilog.info(DOMAIN, TAG, 'load: %{public}d 条', this.cache.size);
  }

  private flush(): void {
    try {
      const out: Record<string, Object> = {};
      this.cache.forEach((v: Object, k: string) => {
        out[k] = v;
      });
      const shape: StoreShape = { values: out };
      const json = JSON.stringify(shape);
      const f = fileIo.openSync(this.storePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        // 2026-12-03 修：原来不传 encoding、且在 try/finally 外 close，
        // 写失败时 fd 泄漏、异常也被上层吞掉 → 设置看起来"已落盘"，磁盘上其实没文件。
        fileIo.writeSync(f.fd, json, { encoding: 'utf-8' });
      } finally {
        fileIo.closeSync(f);
      }
      this.dirty = false;
      hilog.info(DOMAIN, TAG, 'flush: 写入 %{public}d 条 → %{public}s',
        this.cache.size, this.storePath);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'flush 失败: %{public}s', `${e}`);
    }
  }

  /** 复制 List 值，避免持有引用后外部改动影响缓存 */
  private sanitize(v: Object | undefined | null): Object | undefined | null {
    if (Array.isArray(v)) {
      return v.slice() as Object;
    }
    return v;
  }

  /** Dart 侧传来的参数在鸿蒙上是 Map（不是 Record）：用下标取会拿到 undefined。
   *  2026-12-03 实测：args 的 JSON.stringify 是 "{}"、下标取 key 是 undefined，
   *  导致 setString/setInt 全都跳过主逻辑却仍返回 success(true)。 */
  private argOf(args: Object | null, name: string): Object | undefined {
    if (args === null || args === undefined) {
      return undefined;
    }
    if (args instanceof Map) {
      return (args as Map<Object, Object>).get(name);
    }
    return (args as Record<string, Object>)[name];
  }

  private handle(call: MethodCall, result: MethodResult): void {
    hilog.info(DOMAIN, TAG, 'handle 收到: %{public}s args=%{public}s', call.method,
      JSON.stringify(call.args));
    try {
      const m = call.method;
      const args = call.args as Record<string, Object> | null;
      switch (m) {
        case 'getAll': {
          const out = new Map<string, Object>();
          this.cache.forEach((v: Object, k: string) => {
            out.set(k, v);
          });
          result.success(out);
          return;
        }
        case 'setString': case 'setBool': case 'setInt': case 'setDouble': {
          const key = this.argOf(args, 'key') as string;
          const val = this.sanitize(this.argOf(args, 'value'));
          if (key !== undefined && key !== null) {
            if (val === undefined || val === null) {
              this.cache.delete(key);
            } else {
              this.cache.set(key, val);
            }
            this.dirty = true;
            this.flush();
            if (this.dirty) {
              // flush 没成功（dirty 还是 true）→ 如实告诉 Dart 写盘失败
              result.error('PERSIST_FAILED', '设置未能写入磁盘', null);
              return;
            }
          }
          result.success(true);
          return;
        }
        case 'setStringList': {
          const key = this.argOf(args, 'key') as string;
          const list = this.sanitize(this.argOf(args, 'value'));
          if (key !== undefined && key !== null) {
            if (list === undefined || list === null) {
              this.cache.delete(key);
            } else {
              this.cache.set(key, list);
            }
            this.dirty = true;
            this.flush();
          }
          result.success(true);
          return;
        }
        case 'remove': {
          const key = this.argOf(args, 'key') as string;
          if (key !== undefined) {
            this.cache.delete(key);
            this.dirty = true;
            this.flush();
          }
          result.success(true);
          return;
        }
        case 'clear': {
          this.cache.clear();
          this.dirty = true;
          this.flush();
          result.success(true);
          return;
        }
        case 'reload': {
          this.load();
          result.success(true);
          return;
        }
        default:
          hilog.warn(DOMAIN, TAG, '未实现的 shared_prefs 方法: %{public}s', m);
          result.notImplemented();
          return;
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, '%{public}s 抛异常: %{public}s', call.method, `${e}`);
      result.error('PREFS_ERROR', `${e}`, null);
    }
  }
}
