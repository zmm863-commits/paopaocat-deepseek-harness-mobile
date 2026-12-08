package com.dshmobile.dsh_mobile

import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * 屏幕上的**可点元素快照**：给「按元素点」用，而不是让 Agent 拿坐标瞎猜。
 *
 * 怎么取到的：跑一次系统自带的 `uiautomator dump`，读它写出的窗口 XML。
 * 为什么是它 —— 引擎进程（`app_process` 起在 shell 上下文里）**没有**自己的
 * AccessibilityService，而 `uiautomator dump` 走的是系统那条路，shell 权限够用；
 * 它不依赖任何私有 API，ROM 换皮也照样有。
 *
 * 取不到就**返回 null**，由调用方退回 OCR 那条路（见 PhoneAgentBridge 的 /nodes）。
 * 这里刻意不抛异常上去：dump 失败在国产 ROM 上很常见（被省电策略拦、
 * uiautomator 被裁掉），那是环境事实，不是崩溃点。
 *
 * 字段口径（与 Dart 侧 `PhoneAgentNode` 对齐）：
 *  - `text`      节点文本（content-desc 优先于 text —— 图标按钮只有前者）
 *  - `bounds`    [left, top, right, bottom]（屏幕像素）
 *  - `cx`/`cy`   中心点，**直接可以拿去 /tap**
 *  - `clickable` 系统自己标的可点标记
 *  - `source`    恒为 "a11y"（让界面能如实区分"真节点"和 OCR 行）
 */
object NodeSnapshot {

    private const val TAG = "DshLocal"
    private const val DUMP_PATH = "/data/local/tmp/dsh_window_dump.xml"

    /** 返回节点列表；拿不到返回 null（调用方退回 OCR）。 */
    fun dump(): List<JSONObject>? {
        val xml = runDump() ?: return null
        return parse(xml)
    }

    private fun runDump(): String? {
        val candidates = listOf(
            // 新系统：cmd 子命令
            arrayOf("cmd", "uiautomator", "dump", DUMP_PATH),
            // 老系统：独立二进制
            arrayOf("uiautomator", "dump", DUMP_PATH),
        )
        for (cmd in candidates) {
            try {
                val proc = ProcessBuilder(*cmd)
                    .redirectErrorStream(true)
                    .start()
                val out = proc.inputStream.bufferedReader().readText()
                val done = proc.waitFor()
                Log.i(TAG, "uiautomator dump(${cmd.joinToString(" ")}): exit=$done out=${out.take(120)}")
                if (done == 0) {
                    val f = File(DUMP_PATH)
                    if (f.exists() && f.length() > 0) {
                        val text = f.readText()
                        // dump 有时以 "UI hierchary dumped to: ..." 结尾但文件正常，
                        // 所以只以"能不能解析出节点"为准（见 parse）。
                        if (text.contains("<hierarchy")) return text
                    }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "uiautomator dump 失败（${cmd.firstOrNull()}）: ${e.message}")
            }
        }
        return null
    }

    private fun parse(xml: String): List<JSONObject>? {
        return try {
            // 用系统自带的 XmlPullParser 解析，不引第三方依赖：
            // dump 出来的 XML 结构简单（<hierarchy><node .../></hierarchy>），
            // 只要读属性，不需要 DOM。
            val factory = javax.xml.parsers.DocumentBuilderFactory.newInstance()
            factory.isNamespaceAware = false
            val doc = factory.newDocumentBuilder()
                .parse(xml.byteInputStream())
            val nodes = doc.getElementsByTagName("node")
            val out = ArrayList<JSONObject>(nodes.length)
            val screenW = doc.documentElement.getAttribute("bounds").let { boundsW(it) }
            for (i in 0 until nodes.length) {
                val n = nodes.item(i) as org.w3c.dom.Element
                val text = firstNonEmpty(
                    n.getAttribute("content-desc"),
                    n.getAttribute("text"),
                )
                val bounds = parseBounds(n.getAttribute("bounds")) ?: continue
                // 空白 + 零面积 + 铺满整屏的容器（RecyclerView/FrameLayout）都跳过：
                // 它们点下去等于瞎点，列进"可点元素"只会误导。
                if (text.isBlank() && n.getAttribute("clickable") != "true") continue
                val w = bounds[2] - bounds[0]
                val h = bounds[3] - bounds[1]
                if (w <= 0 || h <= 0) continue
                if (screenW > 0 && w >= screenW && h >= screenW) continue

                out.add(JSONObject().apply {
                    put("text", text)
                    put("bounds", JSONArray(bounds.toList()))
                    put("cx", (bounds[0] + bounds[2]) / 2)
                    put("cy", (bounds[1] + bounds[3]) / 2)
                    put("clickable", n.getAttribute("clickable") == "true")
                    put("cls", n.getAttribute("class"))
                    put("source", "a11y")
                })
                if (out.size >= 120) break
            }
            out
        } catch (e: Throwable) {
            Log.w(TAG, "窗口 XML 解析失败: ${e.message}")
            null
        }
    }

    /** `[12,34][56,78]` → intArrayOf(12,34,56,78) */
    private fun parseBounds(s: String): IntArray? {
        if (s.isEmpty()) return null
        val nums = Regex("-?\\d+").findAll(s).mapNotNull { it.value.toIntOrNull() }.toList()
        if (nums.size < 4) return null
        return intArrayOf(nums[0], nums[1], nums[2], nums[3])
    }

    private fun boundsW(s: String): Int {
        val b = parseBounds(s) ?: return 0
        return b[2] - b[0]
    }

    private fun firstNonEmpty(vararg xs: String): String =
        xs.firstOrNull { it.isNotBlank() }?.trim() ?: ""
}
