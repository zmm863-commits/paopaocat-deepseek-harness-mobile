'use strict';
/**
 * ohos-inproc-shim.cjs —— 鸿蒙（HarmonyOS NEXT）上的「进程内 shell」。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 为什么需要它（2026-11-27 真机实证）
 * ════════════════════════════════════════════════════════════════════════════
 *
 * 鸿蒙的 App 沙箱**不允许执行任何外部程序**：
 *
 *   $ bash -c 'echo hi'
 *   Error: spawn /system/bin/sh EACCES      ← 是 EACCES，不是 ENOENT：shell 在，但无权执行
 *
 * `android-exec-shim.cjs` 把 `bash -c CMD` 改写成 `/system/bin/sh -c CMD`，
 * 那只在 Android 上成立（Android 允许 exec 系统 shell）。鸿蒙上第一步就死。
 *
 * 而 DSH 的 bash 工具**写死了** `spawn('bash', ['-c', 命令])`，于是：
 *   · 模型能推理、能发起工具调用（已验证：`5 轮 7 步`）
 *   · 工具本身一定失败 → 生图 / 生视频 / 做 PPT / 画图表 / 口播 / 短剧 全都跑不动
 *
 * 本文件的做法：**不 spawn，直接在 node 里执行命令**。具体地：
 *
 *   1. 拦下 child_process 的 spawn / spawnSync / exec / execSync / execFile*；
 *   2. `node <script> [args]` → **同进程 import()**（脚本本来就是纯 ESM/CJS，
 *      不依赖子进程；`process.argv` 按脚本预期改写）；
 *   3. 常见 shell 动词用 `node:fs` 自己实现：echo/printf/cat/ls/mkdir/rm/cp/mv/
 *      cd/pwd/test/wc/head/tail/grep/true/false；
 *   4. 支持 `&&` `||` `;`、输出重定向 `>` `>>`、`2>&1`、`2>/dev/null`、heredoc、
 *      以及 `| head/tail/wc/grep` 这几种最常见的管道；
 *   5. **执行不了的命令如实报错**（exit 127 + 明确文案），绝不假装成功 ——
 *      模型看到真实原因才能换法子，假装成功只会让它写出一堆假数据。
 *
 * 已知边界（如实写在这里）：
 *   · 没有子进程 = 没有真 shell：`$(...)`、通配、bash 数组、`[[ ]]` 等一律不支持；
 *   · 需要外部二进制的（ffmpeg / python / git）在这里就是**不支持**；
 *   · `npm` / `npx` 同理不支持。
 *
 * 启用条件：`DSH_OHOS_INPROC=1`（由 App 在宿主进程内起 node 时设置）。
 * 通过 `node --require <本文件>` 预加载，必须**排在 android-exec-shim 之后**——
 * 后者先把 bash 改写成 /system/bin/sh，本文件再把 spawn 整个换掉（不再落到 execve）。
 */

const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const { EventEmitter } = require('node:events');
const { Readable } = require('node:stream');
const { pathToFileURL } = require('node:url');


const ACTIVE = process.env.DSH_OHOS_INPROC === '1';
const DEBUG = process.env.DSH_OHOS_INPROC_DEBUG === '1';

function debug(msg) {
  if (DEBUG) process.stderr.write('[ohos-inproc] ' + msg + '\n');
}

// ───────────────────────────────────────────────────────── 命令词法

/** 极简分词：支持单/双引号与反斜杠转义。 */
function tokenize(src) {
  const out = [];
  let cur = '';
  let quote = null;
  let started = false;
  for (let i = 0; i < src.length; i++) {
    const ch = src[i];
    if (quote) {
      if (ch === quote) {
        quote = null;
      } else if (ch === '\\' && quote === '"' && i + 1 < src.length) {
        cur += src[++i];
      } else {
        cur += ch;
      }
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      started = true;
      continue;
    }
    if (ch === '\\' && i + 1 < src.length) {
      cur += src[++i];
      started = true;
      continue;
    }
    if (/\s/.test(ch)) {
      if (started || cur) {
        out.push(cur);
      }
      cur = '';
      started = false;
      continue;
    }
    cur += ch;
    started = true;
  }
  if (started || cur) out.push(cur);
  return out;
}

/**
 * 先把 heredoc 整段抽出来（`cat > f <<'EOF' … EOF`），把正文换成占位标记。
 *
 * 为什么单独一遍：heredoc 的正文里可能有 `;` `&&` `|` 和引号，混在语句切分里
 * 一定出错（本地实测过）。抽干净之后再按行/分隔符切，逻辑就简单了。
 */
function extractHeredocs(script) {
  const heredocs = {};
  const lines = String(script).split('\n');
  const kept = [];
  let pending = null;
  let body = [];
  let index = 0;
  for (const line of lines) {
    if (pending) {
      if (line.trim() === pending.delim) {
        heredocs[pending.name] = body.join('\n') + (body.length ? '\n' : '');
        pending = null;
        body = [];
      } else {
        body.push(line);
      }
      continue;
    }
    const m = /<<-?\s*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1/.exec(line);
    if (m) {
      const name = `__HD${index++}__`;
      kept.push(line.replace(m[0], `<<${name}`));
      pending = { delim: m[2], name };
      continue;
    }
    kept.push(line);
  }
  // 没闭合的 heredoc：把已收集的正文还回去（不丢内容）
  if (pending) heredocs[pending.name] = body.join('\n');
  return { script: kept.join('\n'), heredocs };
}

/** 把脚本切成「一条语句 + 它后面的连接符」。 */
function splitStatements(script) {
  const out = [];
  let buf = '';
  let quote = null;
  for (let i = 0; i < script.length; i++) {
    const ch = script[i];
    if (quote) {
      buf += ch;
      if (ch === quote) quote = null;
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      buf += ch;
      continue;
    }
    if (ch === '\n' || ch === ';') {
      if (buf.trim()) out.push([buf, ';']);
      buf = '';
      continue;
    }
    if (ch === '&' && script[i + 1] === '&') {
      out.push([buf, '&&']);
      buf = '';
      i++;
      continue;
    }
    if (ch === '|' && script[i + 1] === '|') {
      out.push([buf, '||']);
      buf = '';
      i++;
      continue;
    }
    buf += ch;
  }
  if (buf.trim()) out.push([buf, '']);
  return out;
}

/** 解析一条命令里的重定向，返回 { argv, stdoutFile, stdoutAppend, stderrToOut, stderrNull, heredoc }。 */
function parseRedirections(cmdText) {
  const r = { argv: [], stdoutFile: null, stdoutAppend: false, stderrToOut: false, stderrNull: false, heredoc: null };
  const hd = /<<-?\s*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1/.exec(cmdText);
  let text = cmdText;
  if (hd) {
    const name = hd[2];
    r.heredoc = (parseRedirections.lastHeredocs && parseRedirections.lastHeredocs[name]) || '';
    text = cmdText.replace(hd[0], ' ');
  }
  text = text.replace(/>>?\s*([^\s|&;]+)/g, (m, file) => {
    r.stdoutAppend = m.startsWith('>>');
    r.stdoutFile = file;
    return ' ';
  });
  text = text.replace(/2>&1/g, () => {
    r.stderrToOut = true;
    return ' ';
  });
  text = text.replace(/2>\/dev\/null/g, () => {
    r.stderrNull = true;
    return ' ';
  });
  r.argv = tokenize(text);
  return r;
}

// ───────────────────────────────────────────────────────── 内置动词

function readStdinOrHeredoc(state, red) {
  if (red && red.heredoc !== null && red.heredoc !== undefined) return red.heredoc;
  return state.stdin || '';
}

function num(args, dflt) {
  const v = args.find((a) => /^-?\d+$/.test(a));
  return v ? parseInt(v, 10) : dflt;
}

/** 每个内置命令：({ argv, cwd, stdin }) → { out, err, code } */
const BUILTINS = {
  echo(state, args) {
    let i = 0;
    let newline = true;
    if (args[0] === '-n') {
      newline = false;
      i = 1;
    }
    return { out: args.slice(i).join(' ') + (newline ? '\n' : '') };
  },
  printf(state, args) {
    const fmt = args[0] || '';
    const rest = args.slice(1);
    let k = 0;
    const out = fmt.replace(/%[sd]/g, () => String(rest[k++] ?? '')).replace(/\\n/g, '\n').replace(/\\t/g, '\t');
    return { out };
  },
  pwd(state) {
    return { out: state.cwd + '\n' };
  },
  cd(state, args) {
    const target = args[0] || process.env.HOME || '/';
    const next = path.resolve(state.cwd, target);
    try {
      if (!fs.statSync(next).isDirectory()) return { err: `cd: 不是目录: ${target}\n`, code: 1 };
      state.cwd = next;
      return { out: '' };
    } catch (e) {
      return { err: `cd: 不存在: ${target}\n`, code: 1 };
    }
  },
  ls(state, args) {
    const paths = args.filter((a) => !a.startsWith('-'));
    const long = args.some((a) => /^-[a-zA-Z]*l/.test(a));
    const all = args.some((a) => /^-[a-zA-Z]*a/.test(a));
    const asEntry = args.some((a) => /^-[a-zA-Z]*d/.test(a)); // -d：列目录本身而不是内容
    const targets = paths.length ? paths : ['.'];
    let out = '';
    for (const t of targets) {
      const abs = path.resolve(state.cwd, t);
      let st;
      try {
        st = fs.statSync(abs);
      } catch {
        return { err: `ls: 不存在: ${t}\n`, code: 1 };
      }
      if (!st.isDirectory() || asEntry) {
        out += t + '\n';
        continue;
      }
      const names = fs.readdirSync(abs).filter((n) => all || !n.startsWith('.')).sort();
      for (const n of names) {
        if (!long) {
          out += n + '\n';
          continue;
        }
        const s = fs.statSync(path.join(abs, n));
        out += `${s.isDirectory() ? 'd' : '-'}rw-r--r--  ${String(s.size).padStart(8)}  ${n}\n`;
      }
    }
    return { out };
  },
  mkdir(state, args) {
    const dirs = args.filter((a) => !a.startsWith('-'));
    for (const d of dirs) fs.mkdirSync(path.resolve(state.cwd, d), { recursive: true });
    return { out: '' };
  },
  rm(state, args) {
    const flags = args.filter((a) => a.startsWith('-')).join('');
    const recursive = /[rR]/.test(flags);
    for (const f of args.filter((a) => !a.startsWith('-'))) {
      const abs = path.resolve(state.cwd, f);
      try {
        fs.rmSync(abs, { recursive, force: /f/.test(flags) });
      } catch (e) {
        return { err: `rm: ${f}: ${e.code || e.message}\n`, code: 1 };
      }
    }
    return { out: '' };
  },
  cp(state, args) {
    const items = args.filter((a) => !a.startsWith('-'));
    const recursive = args.some((a) => /^-[a-zA-Z]*[rR]/.test(a));
    if (items.length < 2) return { err: 'cp: 需要源与目标\n', code: 1 };
    const dst = path.resolve(state.cwd, items[items.length - 1]);
    for (const s of items.slice(0, -1)) {
      fs.cpSync(path.resolve(state.cwd, s), dst, { recursive });
    }
    return { out: '' };
  },
  mv(state, args) {
    const items = args.filter((a) => !a.startsWith('-'));
    if (items.length < 2) return { err: 'mv: 需要源与目标\n', code: 1 };
    const dst = path.resolve(state.cwd, items[items.length - 1]);
    for (const s of items.slice(0, -1)) fs.renameSync(path.resolve(state.cwd, s), dst);
    return { out: '' };
  },
  cat(state, args, red) {
    const files = args.filter((a) => !a.startsWith('-'));
    if (!files.length) return { out: readStdinOrHeredoc(state, red) };
    let out = '';
    for (const f of files) {
      try {
        out += fs.readFileSync(path.resolve(state.cwd, f), 'utf8');
      } catch (e) {
        return { err: `cat: ${f}: 不存在\n`, code: 1 };
      }
    }
    return { out };
  },
  touch(state, args) {
    for (const f of args.filter((a) => !a.startsWith('-'))) {
      const abs = path.resolve(state.cwd, f);
      if (!fs.existsSync(abs)) fs.writeFileSync(abs, '');
      else fs.utimesSync(abs, new Date(), new Date());
    }
    return { out: '' };
  },
  test(state, args) {
    const a = args[0];
    const target = path.resolve(state.cwd, args[1] || '');
    const ok =
      (a === '-f' && fs.existsSync(target) && fs.statSync(target).isFile()) ||
      (a === '-d' && fs.existsSync(target) && fs.statSync(target).isDirectory()) ||
      (a === '-e' && fs.existsSync(target)) ||
      (a === '-s' && fs.existsSync(target) && fs.statSync(target).size > 0);
    return { out: '', code: ok ? 0 : 1 };
  },
  wc(state, args, red) {
    const files = args.filter((a) => !a.startsWith('-'));
    const countLines = !args.some((a) => /^-[a-zA-Z]*c/.test(a));
    const text = files.length ? fs.readFileSync(path.resolve(state.cwd, files[0]), 'utf8') : readStdinOrHeredoc(state, red);
    const n = countLines ? text.split('\n').length - (text.endsWith('\n') ? 1 : 0) : text.length;
    return { out: String(n) + '\n' };
  },
  head(state, args, red) {
    const n = num(args, 10);
    const files = args.filter((a) => !a.startsWith('-') && !/^\d+$/.test(a));
    const text = files.length ? fs.readFileSync(path.resolve(state.cwd, files[0]), 'utf8') : readStdinOrHeredoc(state, red);
    return { out: text.split('\n').slice(0, n).join('\n') + '\n' };
  },
  tail(state, args, red) {
    const n = num(args, 10);
    const files = args.filter((a) => !a.startsWith('-') && !/^\d+$/.test(a));
    const text = files.length ? fs.readFileSync(path.resolve(state.cwd, files[0]), 'utf8') : readStdinOrHeredoc(state, red);
    return { out: text.split('\n').slice(-n - 1).join('\n') };
  },
  grep(state, args, red) {
    const flags = args.filter((a) => a.startsWith('-')).join('');
    const rest = args.filter((a) => !a.startsWith('-'));
    const pattern = rest[0] || '';
    const files = rest.slice(1);
    const re = new RegExp(pattern, /i/i.test(flags) ? 'i' : '');
    const sources = files.length
      ? files.map((f) => fs.readFileSync(path.resolve(state.cwd, f), 'utf8')).join('\n')
      : readStdinOrHeredoc(state, red);
    const hits = sources.split('\n').filter((l) => re.test(l));
    if (!hits.length) return { out: '', code: 1 };
    return { out: hits.join('\n') + '\n' };
  },
  true(state, args) {
    return { out: '', code: 0 };
  },
  false(state, args) {
    return { out: '', code: 1 };
  },
  which(state, args) {
    return { out: '', code: 1 };
  },
  bash(state, args) {
    // `bash -c 'cmd'` 在进程内再跑一遍（不递归 spawn）
    const ci = args.indexOf('-c');
    if (ci !== -1 && args[ci + 1] !== undefined) {
      return { nested: args[ci + 1] };
    }
    return { err: 'bash: 进程内只支持 -c\n', code: 1 };
  },
};
BUILTINS.sh = BUILTINS.bash;

// ───────────────────────────────────────────────────────── 执行器

/**
 * 等脚本的异步收尾做完（HTTP 回包、下载、重试退避…）。
 *
 * 为什么不能用「进程空闲」判断：这个 node 进程里跑着 DSH 自己的 web server，
 * 永远有 socket/handle 挂着 —— `getActiveResourcesInfo()` 不可能归零
 *（2026-11-27 本地实测：一用它就死等）。
 *
 * 所以用**输出静默窗口**：脚本不再往 stdout/stderr 写东西、且已经静了
 * [quietMs]，就认为结束。脚本普遍会在关键节点打日志（make-image 的
 * `[agnes-image] 请求…` / `ok …`、agnes-retry 的限流提示），静默窗口取 3s
 * 足够区分「正在等」和「已经完事」。硬上限 [maxMs] 兜底，避免真的卡死。
 */
/**
 * 执行脚本期间**统计在飞的网络请求**，并在结束后等它们收尾。
 *
 * 为什么静默窗口不够（2026-11-27 本地实测）：`make-image.mjs` 打完两行日志后
 * 就进 HTTP 等回包（几十秒），期间**一个字都不打** —— 3 秒静默就误判成"跑完了"，
 * 于是工具返回时文件还没落盘（模型看到的就是"生成失败"）。
 *
 * 所以包住 `globalThis.fetch` 与 `node:http(s).request/get` 计数：
 *   · 计数 > 0            → 一定还在干活，继续等；
 *   · 计数 == 0 且静默 ≥quietMs → 认为结束。
 */
function optsTmpDir(state) {
  return state && state.cwd ? path.join(state.cwd, '') : '';
}

function installNetworkTracker() {
  const state = { inFlight: 0 };
  const wrapFetch = (orig) => {
    if (typeof orig !== 'function') return orig;
    return function trackedFetch(...args) {
      state.inFlight += 1;
      const done = () => {
        state.inFlight -= 1;
      };
      let p;
      try {
        p = orig.apply(this, args);
      } catch (e) {
        done();
        throw e;
      }
      if (p && typeof p.then === 'function') {
        return p.then(
          (v) => {
            done();
            return v;
          },
          (e) => {
            done();
            throw e;
          },
        );
      }
      done();
      return p;
    };
  };

  const realFetch = globalThis.fetch;
  if (typeof realFetch === 'function') globalThis.fetch = wrapFetch(realFetch);

  for (const modName of ['node:http', 'node:https']) {
    let mod;
    try {
      mod = require(modName);
    } catch {
      continue;
    }
    for (const fnName of ['request', 'get']) {
      const orig = mod[fnName];
      if (typeof orig !== 'function') continue;
      mod[fnName] = function trackedRequest(...args) {
        state.inFlight += 1;
        let settled = false;
        const done = () => {
          if (settled) return;
          settled = true;
          state.inFlight -= 1;
        };
        try {
          const req = orig.apply(this, args);
          if (req && typeof req.once === 'function') {
            // ⚠️ 只在 request 的 close 上减计数会**放得太早**：真机实测
            // make-image 的图片下载还没收完就判"结束了"，导致最后的
            // `[agnes-image] ok …` 行没被回传（模型以为失败，其实文件已落盘）。
            // 改成等 **response 的 end/close**。
            req.once('response', (res) => {
              if (res && typeof res.once === 'function') {
                res.once('end', done);
                res.once('close', done);
                res.once('error', done);
              } else {
                done();
              }
            });
            req.once('error', done);
            req.once('timeout', done);
            req.once('close', () => {
              // 没有 response 的 close（连接失败）才算结束
              if (!req.__dshResponded) done();
            });
            const origOn = req.on && req.on.bind(req);
            if (origOn) {
              req.on('response', () => {
                req.__dshResponded = true;
              });
            }
          }
          return req;
        } catch (e) {
          done();
          throw e;
        }
      };
    }
  }

  return {
    state,
    restore() {
      if (typeof realFetch === 'function') globalThis.fetch = realFetch;
    },
  };
}

/**
 * 收尾判定。
 *
 * 真机实测（2026-11-27）：jitless 模式下 `fetch` 被换成 node-fetch，而 node-fetch
 * 在**加载时**就把 `https.request` 抓走了 —— 我们再包一层计数对它无效，于是
 * make-image 的图片下载期间计数仍为 0，会被误判"结束"（ok 行丢失、文件其实已落盘）。
 *
 * 所以改用**脚本自己的完成标记**：本项目的工具箱脚本都以
 *   `[xxx] ok …` / `[xxx] 失败/persistence …`
 * 收尾。看到这种行 → 再静默 [tailQuiet] 就收；没看到 → 用很长的静默窗口兜底。
 */
function makeQuietWaiter(getText, netState) {
  const DONE_MARK = /\[[\w-]+\]\s*(ok\b|失败|错误|error\b)/i;
  return async function waitQuiet(tailQuiet = 2500, maxMs = 300000) {
    const started = Date.now();
    let lastLen = getText().length;
    let quietSince = Date.now();
    while (Date.now() - started < maxMs) {
      await new Promise((r) => setTimeout(r, 200));
      const text = getText();
      const inFlight = netState ? netState.inFlight : 0;
      if (text.length !== lastLen || inFlight > 0) {
        lastLen = text.length;
        quietSince = Date.now();
        continue;
      }
      const quietFor = Date.now() - quietSince;
      const done = DONE_MARK.test(text);
      // 有完成标记：静默 2.5s 立刻收（快，且不会丢 ok 行）。
      // 没有标记：**必须等够久** —— 生图要三十多秒才打 ok 行，之前只等 30s
      // 就收工，ok 行正好被切掉（2026-11-27 真机复现两次）。120s 兜底。
      if (done ? quietFor >= tailQuiet : quietFor >= 120000) return true;
    }
    return false;
  };
}

/**
 * 同进程执行一个 JS 脚本（等价于 `node script args…`）—— 用 **worker_threads**。
 *
 * 为什么不用主线程 `import()`：拿不到"脚本真的干完了"这个信号（见
 * `ohos-inproc-worker.mjs` 的注释）。worker 的 `exit` 事件就是真信号，
 * 且 `stdout: true` 给的是独立可读流，输出不会串。
 */
async function runNodeScript(scriptPath, scriptArgs, opts, emit) {
  const abs = path.resolve(opts.cwd || process.cwd(), scriptPath);
  if (!fs.existsSync(abs)) {
    return { out: '', err: `node: 找不到脚本 ${scriptPath}\n`, code: 127 };
  }

  const workerFile = path.join(__dirname, 'ohos-inproc-worker.mjs');
  if (!fs.existsSync(workerFile)) {
    return {
      out: '',
      err: `[鸿蒙进程内] 缺少 worker 引导文件 ${workerFile}（随包资源没落盘？）\n`,
      code: 127,
    };
  }

  const { Worker } = require('node:worker_threads');
  let worker;
  try {
    worker = new Worker(workerFile, {
      workerData: { scriptPath: abs, argv: scriptArgs },
      stdout: true,
      stderr: true,
      // 脚本可能校验 cwd；worker 默认继承，显式指定更稳
      // （Worker 没有 cwd 选项 → 用 process.chdir 会影响主进程，所以不动）
    });
  } catch (e) {
    return { out: '', err: `[鸿蒙进程内] 起 worker 失败: ${e && e.message}\n`, code: 1 };
  }

  let out = '';
  let err = '';
  if (worker.stdout) {
    worker.stdout.on('data', (d) => {
      const t = d.toString();
      out += t;
      if (emit && emit.out) emit.out(t);
    });
  }
  if (worker.stderr) {
    worker.stderr.on('data', (d) => {
      const t = d.toString();
      err += t;
      if (emit && emit.err) emit.err(t);
    });
  }

  const code = await new Promise((resolve) => {
    worker.once('exit', (c) => resolve(c === undefined ? 0 : c));
    worker.once('error', (e) => {
      err += `[鸿蒙进程内] worker 错误: ${e && e.message}\n`;
      resolve(1);
    });
  });

  return { out, err, code };
}

/** 执行一条（不含分隔符的）语句。 */
async function runOne(rawCmd, state) {
  const red = parseRedirections(rawCmd);
  const argv = red.argv;
  if (!argv.length) return { out: '', err: '', code: 0 };

  // 管道：只支持右侧是 head/tail/wc/grep
  const pipeIdx = argv.indexOf('|');
  let leftArgv = argv;
  let pipeRight = null;
  if (pipeIdx !== -1) {
    leftArgv = argv.slice(0, pipeIdx);
    pipeRight = argv.slice(pipeIdx + 1);
  }

  let result;
  const name = leftArgv[0];

  // ffmpeg / ffprobe：鸿蒙上不是可执行文件，而是**进程内库**（见 runFfmpegInProcess）。
  // 这一支必须放在"未知命令 → 127"之前，否则 `ffmpeg -i …` 会被直接判成不支持。
  const ffKind = ffmpegKindOf(name);
  if (ffKind) {
    const ff = runFfmpegInProcess(ffKind, leftArgv.slice(1), state && state.emit);
    // 有 emit（spawn 路径）时输出已经流出去了，别在上层再拼一遍，否则会重复。
    if (state && state.emit) return { out: '', err: '', code: ff.code };
    return ff;
  }

  if (name === 'node') {
    const rest = leftArgv.slice(1);
    // 跳过 --expose-internals / --require 之类的 node 参数
    let i = 0;
    let evalCode = null;
    while (i < rest.length && rest[i].startsWith('-')) {
      if (rest[i] === '--require' || rest[i] === '-r') {
        i += 2;
        continue;
      }
      // `node -e "代码"` / `node --eval "代码"`：模型很爱用，鸿蒙上同样不能起进程，
      // 这里把代码落到临时文件、再交给 worker 跑（等价语义）。
      if (rest[i] === '-e' || rest[i] === '--eval' || rest[i] === '-p' || rest[i] === '--print') {
        evalCode = rest[i + 1] ?? '';
        i += 2;
        break;
      }
      i += 1;
    }
    if (evalCode !== null) {
      const tmpDir = String(process.env.DSH_ANDROID_TMPDIR || optsTmpDir(state) || '.');
      // 用 .cjs：`node -e` 的语义就是 CJS（模型写的代码大量用 require）
      const inlinePath = path.join(tmpDir, `.dsh-inline-${Date.now()}-${Math.floor(Math.random() * 1e6)}.cjs`);
      try {
        fs.writeFileSync(inlinePath, evalCode, 'utf8');
        result = await runNodeScript(inlinePath, rest.slice(i), state, state.emit);
      } finally {
        try {
          fs.unlinkSync(inlinePath);
        } catch {
          /* 临时文件删不掉不影响结果 */
        }
      }
    } else {
      result = await runNodeScript(rest[i], rest.slice(i + 1), state, state.emit);
    }
  } else if (Object.prototype.hasOwnProperty.call(BUILTINS, name)) {
    try {
      result = BUILTINS[name](state, leftArgv.slice(1), red);
      if (result && result.nested !== undefined) {
        result = await runScript(result.nested, state);
      }
    } catch (e) {
      result = { out: '', err: `${name}: ${e && e.message ? e.message : String(e)}\n`, code: 1 };
    }
  } else {
    result = {
      out: '',
      err:
        `[鸿蒙] 不带这个命令：${name}\n` +
        `进程内 shim 只实现了 echo/printf/cat/ls/mkdir/rm/cp/mv/cd/pwd/touch/test/wc/head/tail/grep/node。\n` +
        `需要外部程序的（bash 语法、ffmpeg、python、git、npm…）在鸿蒙上跑不了 —— 请换用 node 脚本或纯文件操作。\n`,
      code: 127,
    };
  }

  if (pipeRight && pipeRight.length) {
    const outText = result.out || '';
    const pr = { argv: pipeRight, stdoutFile: null, heredoc: null };
    state.stdin = outText;
    const sub = BUILTINS[pipeRight[0]]
      ? BUILTINS[pipeRight[0]](state, pipeRight.slice(1), pr)
      : { err: `管道右侧不支持: ${pipeRight[0]}\n`, code: 2 };
    state.stdin = '';
    result = { ...sub, out: sub.out || '' };
  }

  // 输出落盘
  if (red.stdoutFile) {
    const abs = path.resolve(state.cwd, red.stdoutFile);
    fs.mkdirSync(path.dirname(abs), { recursive: true });
    const payload = (result.out || '') + (red.stderrToOut ? result.err || '' : '');
    if (red.stdoutAppend) fs.appendFileSync(abs, payload);
    else fs.writeFileSync(abs, payload);
    result = { ...result, out: '', err: red.stderrToOut ? '' : result.err };
  }
  if (red.stderrNull) result = { ...result, err: '' };
  return result;
}

/** 跑一整段脚本（处理 && || ;）。 */
async function runScript(script, state) {
  const extracted = extractHeredocs(String(script));
  parseRedirections.lastHeredocs = extracted.heredocs;
  const stmts = splitStatements(extracted.script);
  let out = '';
  let err = '';
  let code = 0;
  let skipNext = null; // 'and' | 'or'
  for (const [text, opAfter] of stmts) {
    if (!text.trim()) continue;
    if (skipNext === 'and' && code !== 0) {
      skipNext = opAfter === '&&' ? 'and' : opAfter === '||' ? 'or' : null;
      continue;
    }
    if (skipNext === 'or' && code === 0) {
      skipNext = opAfter === '&&' ? 'and' : opAfter === '||' ? 'or' : null;
      continue;
    }
    const r = await runOne(text, state);
    out += r.out || '';
    err += r.err || '';
    code = r.code || 0;
    skipNext = opAfter === '&&' ? 'and' : opAfter === '||' ? 'or' : null;
  }
  return { out, err, code };
}

// ─────────────────────────────────────────── ffmpeg / ffprobe（进程内库）

/**
 * 鸿蒙上 ffmpeg **不是可执行文件**：Android 那套是把 libffmpeg.so 当 ELF 直接 exec，
 * 鸿蒙禁止 exec，所以改成加载本地库调用：
 *
 *   `spawn('<...>/libffmpeg.so', args)` → 本 shim 拦下 → 加载 addon
 *   （libohosffmpegnode.so，内部 dlopen libohosffmpeg_entry.so 调 ffmpeg_main）。
 *
 * addon 为什么要 dlopen 两个入口库：ffmpeg 与 ffprobe 的 fftools 有同名全局
 * （program_name / show_help_default…），静态链到一起会符号冲突。
 */
let _ffmpegAddon;
let lastFfmpegAddonError = '';
let _ffmpegAddonTried = false;

function loadFfmpegAddon() {
  if (_ffmpegAddonTried) return _ffmpegAddon;
  _ffmpegAddonTried = true;
  const addonPath = String(process.env.DSH_OHOS_FFMPEG_ADDON || '').trim();
  if (!addonPath) {
    debug('没有 DSH_OHOS_FFMPEG_ADDON —— ffmpeg/ffprobe 走不了进程内库');
    return undefined;
  }
  try {
    // 用**真正的 Module** 去 dlopen（不要传 {exports:{}} 这种假对象）。
    const Module = require('node:module');
    const mod = new Module(addonPath, null);
    process.dlopen(mod, addonPath);
    _ffmpegAddon = mod.exports;
    debug('已加载 ffmpeg addon: ' + addonPath + ' ready=' + String(_ffmpegAddon && _ffmpegAddon.ready));
  } catch (e) {
    const msg = '加载 ffmpeg addon 失败：' + (e && e.message ? e.message : String(e));
    debug(msg);
    lastFfmpegAddonError = msg;
  }
  return _ffmpegAddon;
}

/** 这个命令是不是 ffmpeg / ffprobe（裸名、绝对路径、或 Android 那套 libffmpeg.so）。 */
function ffmpegKindOf(command) {
  const cmd = String(command || '');
  const base = cmd.split('/').pop().toLowerCase();
  if (base.includes('ffprobe')) return 'ffprobe';
  if (base.includes('ffmpeg')) return 'ffmpeg';
  return null;
}

function runFfmpegInProcess(kind, args, emit) {
  const addon = loadFfmpegAddon();
  if (!addon) {
    return {
      out: '',
      err:
        '[鸿蒙] ffmpeg 进程内库不可用（addon 未加载）\n' +
        (lastFfmpegAddonError ? `原因：${lastFfmpegAddonError}\n` : '') +
        `addon 路径：${process.env.DSH_OHOS_FFMPEG_ADDON || '(未设置)'}\n`,
      code: 127,
    };
  }
  const fn = kind === 'ffprobe' ? addon.runFfprobe : addon.runFfmpeg;
  if (typeof fn !== 'function') {
    return { out: '', err: `[鸿蒙] addon 缺少 ${kind} 入口\n`, code: 127 };
  }
  let r;
  try {
    r = fn(args);
  } catch (e) {
    return { out: '', err: `[鸿蒙] ${kind} 调用异常: ${e && e.message}\n`, code: 1 };
  }
  // ⚠️ 必须分开：ffprobe 的结果在 **stdout**，ffmpeg 的报错在 **stderr**。
  //    合在一起会让脚本解析错（真机/本地都踩过）。
  const out = (r && r.out) || '';
  const err = (r && r.err) || '';
  debug(`ffmpeg(${kind}) code=${r && r.code} outLen=${out.length} errLen=${err.length}`);
  // addon 内部 runner 为 NULL 时它只能返回 -1 且没有任何输出 —— 把诊断补上，
  // 否则模型看到的就是"命令静默返回、什么都没有"（2026-11-28 真机踩过）。
  let finalErr = err;
  if (r && r.code === -1 && !out && !err) {
    finalErr = `[鸿蒙] ${kind} 入口未加载 —— ${String(addon.info || '无诊断信息')}\n`;
  }
  if (out && emit && emit.out) emit.out(out);
  if (finalErr && emit && emit.err) emit.err(finalErr);
  return { out, err: finalErr, code: (r && typeof r.code === 'number') ? r.code : 1 };
}

// ───────────────────────────────────────────────────── 假 ChildProcess

function makeFakeChild(promiseFactory, opts) {
  const child = new EventEmitter();
  child.pid = 40000 + Math.floor(Math.random() * 1000);
  child.stdout = new Readable({ read() {} });
  child.stderr = new Readable({ read() {} });
  child.stdin = new Readable({ read() {} });
  child.stdin.end = () => {};
  child.killed = false;
  child.kill = () => {
    child.killed = true;
    child.emit('exit', 137, null);
    return true;
  };

  // 边跑边回传：把执行器产生的新增输出立刻推给工具（长任务能看到进度），
  // 同时记下"已经推过多少"，收尾时只补差额，不重复。
  const pushed = { out: 0, err: 0 };
  const emit = {
    out: (text) => {
      if (!text) return;
      pushed.out += text.length;
      child.stdout.push(Buffer.from(text));
    },
    err: (text) => {
      if (!text) return;
      pushed.err += text.length;
      child.stderr.push(Buffer.from(text));
    },
  };

  promiseFactory(emit)
    .then(({ out = '', err = '', code }) => {
      // ⚠️ 必须让出一次事件循环再推剩余数据：ffmpeg/ffprobe 分支是**同步**返回的，
      //    如果在这里立刻 push，调用方还没来得及挂 'data' 监听，9 字节的 ffprobe
      //    输出就会丢（2026-11-28 实测：转码后紧接着 ffprobe 永远读到空）。
      setImmediate(() => {
        const restOut = out.slice(pushed.out);
        const restErr = err.slice(pushed.err);
        if (restOut) child.stdout.push(Buffer.from(restOut));
        child.stdout.push(null);
        if (restErr) child.stderr.push(Buffer.from(restErr));
        child.stderr.push(null);
        child.emit('close', code || 0, null);
        child.emit('exit', code || 0, null);
      });
    })
    .catch((e) => {
      const msg = `[鸿蒙进程内] 执行器异常: ${e && e.stack ? e.stack : String(e)}\n`;
      child.stderr.push(Buffer.from(msg));
      child.stderr.push(null);
      child.stdout.push(null);
      child.emit('close', 1, null);
      child.emit('exit', 1, null);
    });
  return child;
}

// ───────────────────────────────────────────────────────── 接管

function install() {
  const cp = require('node:child_process');

  const originals = {
    spawn: cp.spawn,
    spawnSync: cp.spawnSync,
    exec: cp.exec,
    execSync: cp.execSync,
    execFile: cp.execFile,
    execFileSync: cp.execFileSync,
  };

  /** 把 (command[, args][, opts]) 归一成「一段脚本文本」。 */
  function toScript(command, args) {
    const cmd = String(command);
    const isShell = cmd === 'bash' || cmd === '/bin/bash' || cmd === 'sh' || cmd === '/bin/sh' || cmd === '/system/bin/sh';
    if (isShell && Array.isArray(args)) {
      // ⚠️ DSH 实际用的是 `bash -lc CMD`（登录 shell），只认 `-c` 会漏
      //（漏了就会把 "-lc node …" 当命令名 → 模型的观感是"跑了但没输出"）。
      const ci = args.findIndex((a) => /^-[a-zA-Z]*c[a-zA-Z]*$/.test(a));
      if (ci !== -1) return String(args[ci + 1] ?? '');
      return args.join(' ');
    }
    if (isShell && !Array.isArray(args)) return '';
    if (Array.isArray(args) && args.length) {
      return [cmd, ...args].map((a) => (/[\s'"]/.test(String(a)) ? JSON.stringify(String(a)) : String(a))).join(' ');
    }
    // 没有 argv 且不是 shell（`spawn('ls -l')` 这种误用）：原样当脚本
    return cmd;
  }

  function baseState(opts) {
    return {
      cwd: (opts && (opts.cwd || opts.workingDirectory)) || process.cwd(),
      stdin: '',
    };
  }

  cp.spawn = function shimSpawn(command, args, opts) {
    const o = Array.isArray(args) ? opts : args;
    const kind = ffmpegKindOf(command, args);
    if (kind) {
      // ffmpeg / ffprobe：**进程内库调用**，不是 spawn
      const ffArgs = Array.isArray(args) ? args.slice() : [];
      debug('spawn→进程内 ' + kind + ': ' + JSON.stringify(ffArgs).slice(0, 120));
      return makeFakeChild(async (emit) => runFfmpegInProcess(kind, ffArgs, emit), o);
    }
    const script = toScript(command, args);
    debug('spawn: ' + JSON.stringify(script).slice(0, 120));
    const st = baseState(o);
    return makeFakeChild(async (emit) => {
      st.emit = emit;
      return runScript(script, st);
    }, o);
  };

  cp.spawnSync = function shimSpawnSync(command, args, opts) {
    // 同步版本：这里**不**真实同步执行（会阻塞事件循环又拿不到结果），
    // 返回一个「不支持」的结果，让调用方走异步路径或如实报错。
    const o = Array.isArray(args) ? opts : args;
    return {
      pid: 0,
      status: 1,
      signal: null,
      output: [null, Buffer.from(''), Buffer.from('[鸿蒙] spawnSync 不支持（请用异步 spawn/exec）\n')],
      stdout: Buffer.from(''),
      stderr: Buffer.from('[鸿蒙] spawnSync 不支持（请用异步 spawn/exec）\n'),
      error: new Error('ohos inproc: spawnSync unsupported'),
      ...o,
    };
  };

  cp.exec = function shimExec(command, opts, cb) {
    const o = typeof opts === 'function' ? {} : opts;
    const callback = typeof opts === 'function' ? opts : cb;
    const st = baseState(o);
    const child = makeFakeChild(async (emit) => {
      st.emit = emit;
      return runScript(String(command), st);
    }, o);
    let out = '';
    let err = '';
    child.stdout.on('data', (d) => (out += d.toString()));
    child.stderr.on('data', (d) => (err += d.toString()));
    child.on('close', (code) => {
      if (typeof callback === 'function') {
        const error = code === 0 ? null : Object.assign(new Error(`命令失败: ${code}`), { code, stdout: out, stderr: err });
        callback(error, out, err);
      }
    });
    return child;
  };

  cp.execSync = function shimExecSync() {
    throw new Error('[鸿蒙] execSync 不支持：进程内无法同步等待命令，请改用异步 API');
  };

  cp.execFile = function shimExecFile(file, args, opts, cb) {
    const kind = ffmpegKindOf(file, args);
    if (kind) {
      const ffArgs = Array.isArray(args) ? args.slice() : [];
      const o2 = typeof args === 'function' ? {} : Array.isArray(args) ? opts : args;
      const cb2 = [opts, cb].find((x) => typeof x === 'function');
      const child = makeFakeChild(async (emit) => runFfmpegInProcess(kind, ffArgs, emit), o2 || {});
      let out = ''; let err = '';
      child.stdout.on('data', (d) => (out += d.toString()));
      child.stderr.on('data', (d) => (err += d.toString()));
      child.on('close', (code) => {
        if (typeof cb2 === 'function') {
          cb2(code === 0 ? null : Object.assign(new Error('ffmpeg 失败: ' + code), { code, stdout: out, stderr: err }), out, err);
        }
      });
      return child;
    }
    const o = typeof args === 'function' ? {} : Array.isArray(args) ? opts : args;
    const argv = Array.isArray(args) ? args : [];
    const callback = [opts, cb].find((x) => typeof x === 'function');
    return cp.exec(toScript(file, argv), o || {}, callback);
  };

  cp.execFileSync = function shimExecFileSync(file, args) {
    const argv = Array.isArray(args) ? args : [];
    throw new Error(`[鸿蒙] execFileSync 不支持（${file} ${argv.join(' ')}）`);
  };

  debug('已接管 child_process（进程内执行，不再 spawn）');
  void originals;
  void fsp;
}

if (ACTIVE) {
  install();
  debug('启用');
}

module.exports = {
  isActive: () => ACTIVE,
  tokenize,
  splitStatements,
  extractHeredocs,
  parseRedirections,
  runScript,
};
