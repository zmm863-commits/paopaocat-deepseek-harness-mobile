/**
 * ohos-inproc-worker.mjs —— 在 **worker_threads** 里跑一个脚本（主线程由 shim 等待）。
 *
 * 为什么要有这个文件（2026-11-27 真机/本地实测）：
 *
 * 直接在**主线程** `import()` 跑脚本，无法知道它什么时候真正干完 ——
 * 工具脚本普遍写成 `main().catch(...)`，模块体一返回 `import()` 就 resolve，
 * 而真正的活儿（HTTP 下载、轮询）还在跑。我先后试过三种收尾判定：
 *   ① 进程空闲（`getActiveResourcesInfo`）→ 不可用：DSH 自己的 web server 常挂 socket；
 *   ② 在飞请求计数 → 部分失效：jitless 下 `fetch` 是启动时替换的 node-fetch，
 *      它早把 `https.request` 抓走了，后包的统计看不到；
 *   ③ 输出完成标记 `[xxx] ok` + 静默窗口 → 脚本没打标记时（如 parse-pdf）要白等 120s，
 *      有标记时又偶发丢最后一行。
 *
 * worker 给的是**真的生命周期**：worker 'exit' 就代表脚本的顶层代码与所有异步任务都结束了
 *（worker 内事件循环空了会自动退出），并且 `stdout: true` 能拿到**独立可读流**，
 * 输出不会串到主进程。仍然是**同进程、零 spawn**，符合鸿蒙的沙箱限制。
 */

import { workerData } from 'node:worker_threads';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';

const { scriptPath, argv } = workerData;

// 让脚本看到的 process.argv 与真实 `node script args…` 一致
process.argv = ['node', scriptPath, ...argv];

const require = createRequire(import.meta.url);

function looksLikeCjs(file) {
  if (/\.cjs$/.test(file)) return true;
  if (/\.mjs$/.test(file)) return false;
  try {
    const pkg = JSON.parse(fs.readFileSync(path.join(path.dirname(file), 'package.json'), 'utf8'));
    return pkg.type !== 'module';
  } catch {
    return /\.js$/.test(file);
  }
}

try {
  if (looksLikeCjs(scriptPath)) {
    require(scriptPath);
  } else {
    await import(pathToFileURL(scriptPath).href);
  }
} catch (e) {
  // 脚本自身抛错：写到 stderr，并用非 0 退出码让调用方看见
  process.stderr.write(`[鸿蒙进程内] 脚本异常: ${e && e.stack ? e.stack : String(e)}\n`);
  process.exitCode = 1;
}
