package vime

import java.io.File

object Demo {
    init { System.loadLibrary("vime_demo") }

    // The result contains the insertion and remaining preedit as UTF-8.
    private external fun convert(dictionary: ByteArray, language: Int, keys: ByteArray,
                                 range: Int): Array<ByteArray>?

    @JvmStatic fun main(args: Array<String>) {
        val dictionary = File(args.single()).readBytes()
        fun replay(language: Int, keys: String, range: Int, commit: String, suffix: String) {
            val result = checkNotNull(convert(dictionary, language, keys.encodeToByteArray(), range))
            val strings = result.map { it.decodeToString(throwOnInvalidSequence = true) }
            check(strings == listOf(commit, suffix))
            println(strings.joinToString(" "))
        }
        replay(1, "nihao", 2, "你", "hao")
        replay(2, "かなへんかん", 2, "仮名", "へんかん")
    }
}
