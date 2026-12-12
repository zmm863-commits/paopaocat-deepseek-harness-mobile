package com.dshmobile.dsh_mobile

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.File
import java.io.RandomAccessFile

/**
 * 本地语音输入用的录音器：把麦克风采成 **16 kHz / 单声道 / 16-bit PCM**，写成标准 WAV。
 *
 * 为什么自己录而不是继续用系统识别：
 * 设备实测（XT2551-3）系统那个识别服务对第三方 App 不真正转发请求
 * （日志 `no #startListening has been invoked yet`），起得来但拿不到结果。
 * 识别改由随包的 sherpa-onnx 离线模型做（见 `local/asr_engine.dart`），
 * 这里只负责"拿到一段可信的音频"。
 *
 * 采样率固定 16000：sherpa 的 paraformer 模型就是按 16 kHz 训练的，
 * 换采样率要先重采样，而重采样是另一个坑（音高/语速都会漂）。
 *
 * 线程模型：录音线程只做 `read` 写文件，主线程通过 [stop] 收尾 —— stop 会等
 * 录音线程退出后才返回，保证 WAV 头里的长度字段写对了再交给上层。
 */
class VoiceRecorder {

    companion object {
        private const val TAG = "DshVoice"
        const val SAMPLE_RATE = 16000
    }

    private var record: AudioRecord? = null
    private var thread: Thread? = null
    private var outFile: File? = null
    private var dataBytes = 0L

    @Volatile private var running = false

    private val main = Handler(Looper.getMainLooper())

    val active: Boolean get() = running

    /**
     * 开始录音。返回 false 表示麦克风被占用/建不起来（不回抛异常：
     * 调用方只需要"成没成"，原因写日志）。
     */
    @SuppressLint("MissingPermission") // 调用方（MainActivity）先确认 RECORD_AUDIO
    fun start(target: File): Boolean {
        stop()
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) {
            Log.w(TAG, "getMinBufferSize 失败：$minBuf")
            return false
        }
        val rec = try {
            AudioRecord(
                // VOICE_RECOGNITION：系统会走通话链路的降噪，比 DEFAULT 干净。
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 4,
            )
        } catch (e: Throwable) {
            Log.w(TAG, "AudioRecord 创建失败：${e.message}")
            return false
        }
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            Log.w(TAG, "AudioRecord 未初始化 state=${rec.state}")
            try { rec.release() } catch (_: Throwable) {}
            return false
        }

        try {
            target.parentFile?.mkdirs()
            if (target.exists()) target.delete()
            // 先写 44 字节占位头，录完再回填长度（WAV 的 RIFF/data 长度必须准确）。
            RandomAccessFile(target, "rw").use { it.write(ByteArray(44)) }
        } catch (e: Throwable) {
            Log.w(TAG, "准备输出文件失败：${e.message}")
            try { rec.release() } catch (_: Throwable) {}
            return false
        }

        record = rec
        outFile = target
        dataBytes = 0
        running = true
        try {
            rec.startRecording()
        } catch (e: Throwable) {
            Log.w(TAG, "startRecording 失败：${e.message}")
            running = false
            try { rec.release() } catch (_: Throwable) {}
            record = null
            return false
        }

        thread = Thread {
            val buf = ByteArray(minBuf)
            try {
                RandomAccessFile(target, "rw").use { raf ->
                    raf.seek(44)
                    while (running) {
                        val n = rec.read(buf, 0, buf.size)
                        if (n > 0) {
                            raf.write(buf, 0, n)
                            dataBytes += n
                        } else if (n < 0) {
                            Log.w(TAG, "read 返回 $n，停止录音")
                            break
                        }
                    }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "录音线程异常：${e.message}")
            }
        }.also { it.name = "dsh-voice-rec"; it.start() }
        return true
    }

    /**
     * 停止录音并收尾。返回 WAV 路径（失败返回 null）。
     * 会**等录音线程退出**再写头 —— 否则最后几百毫秒会丢。
     */
    fun stop(): String? {
        if (!running && record == null) return null
        running = false
        val rec = record
        record = null
        try {
            rec?.stop()
        } catch (e: Throwable) {
            Log.w(TAG, "stop 异常：${e.message}")
        }
        try { rec?.release() } catch (_: Throwable) {}
        try {
            thread?.join(1200)
        } catch (_: InterruptedException) {}
        thread = null
        val f = outFile
        outFile = null
        if (f == null || !f.exists()) return null
        writeWavHeader(f, dataBytes)
        Log.i(TAG, "录音完成：${f.name} ${dataBytes} 字节 PCM")
        return f.absolutePath
    }

    /** 把 44 字节 WAV 头写到文件开头（16-bit 单声道）。 */
    private fun writeWavHeader(f: File, pcmBytes: Long) {
        try {
            RandomAccessFile(f, "rw").use { raf ->
                val dataLen = pcmBytes.toInt()
                val riffLen = 36 + dataLen
                val h = ByteArray(44)
                fun putAscii(off: Int, s: String) {
                    for (i in s.indices) h[off + i] = s[i].code.toByte()
                }
                fun putIntLE(off: Int, v: Int) {
                    h[off] = (v and 0xFF).toByte()
                    h[off + 1] = ((v shr 8) and 0xFF).toByte()
                    h[off + 2] = ((v shr 16) and 0xFF).toByte()
                    h[off + 3] = ((v shr 24) and 0xFF).toByte()
                }
                fun putShortLE(off: Int, v: Int) {
                    h[off] = (v and 0xFF).toByte()
                    h[off + 1] = ((v shr 8) and 0xFF).toByte()
                }
                putAscii(0, "RIFF"); putIntLE(4, riffLen); putAscii(8, "WAVE")
                putAscii(12, "fmt "); putIntLE(16, 16)
                putShortLE(20, 1)                       // PCM
                putShortLE(22, 1)                       // 单声道
                putIntLE(24, SAMPLE_RATE)
                putIntLE(28, SAMPLE_RATE * 2)           // byte rate
                putShortLE(32, 2)                       // block align
                putShortLE(34, 16)                      // bits
                putAscii(36, "data"); putIntLE(40, dataLen)
                raf.seek(0); raf.write(h)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "写 WAV 头失败：${e.message}")
        }
    }
}
