package com.voltline.vime

import android.app.Activity
import android.app.Instrumentation
import android.content.Context
import android.inputmethodservice.InputMethodService
import android.os.Bundle
import android.text.InputType
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.EditText
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import com.voltline.vime.engine.*
import com.voltline.vime.ime.*
import com.voltline.vime.keyboard.*

/** Drive the Android controller and a real Editable in the isolated probe process. */
class NativeInstrumentation : Instrumentation() {
    private class Field(context: Context) : InputMethodService() {
        init { attachBaseContext(context) }
        val view = EditText(context)
        val info = EditorInfo()
        val connection = requireNotNull(view.onCreateInputConnection(info))
        override fun getCurrentInputConnection(): InputConnection = connection
        override fun getCurrentInputEditorInfo(): EditorInfo = info
        override fun sendDownUpKeyEvents(keyCode: Int) {
            view.onKeyDown(keyCode, KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
            view.onKeyUp(keyCode, KeyEvent(KeyEvent.ACTION_UP, keyCode))
        }
    }

    private lateinit var editor: Field
    private lateinit var keyboard: KeyboardController
    private val report = StringBuilder()
    private val text get() = editor.view.text.toString()

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    private fun ui(body: () -> Unit) {
        var failure: Throwable? = null
        runOnMainSync { try { body() } catch (error: Throwable) { failure = error } }
        failure?.let { throw it }
    }

    private fun field(language: Int, layout: Int = 0, password: Boolean = false) {
        keyboard.finishInput()
        editor.view.setText("")
        editor.info.inputType = InputType.TYPE_CLASS_TEXT or
            (if (password) InputType.TYPE_TEXT_VARIATION_PASSWORD else 0)
        keyboard.prefs.language = language
        keyboard.prefs.layout = layout
        keyboard.startInput(false)
        if (keyboard.state.english && !password) keyboard.toggleEnglish()
    }

    private fun type(keys: String) = keys.forEach { keyboard.type(it.toString()) }
    private fun choose(value: String) {
        val item = keyboard.state.candidates.firstOrNull { it.text == value }
            ?: error("No $value for ${keyboard.state.preedit}")
        keyboard.select(item.index)
    }
    private fun expect(value: String, offset: Int = value.length) {
        check(text == value && editor.view.selectionStart == offset && editor.view.selectionEnd == offset) {
            "Expected $value at $offset, got $text at ${editor.view.selectionStart}"
        }
    }

    private fun selection(language: Int, word: String, reading: String) {
        ui {
            field(language)
            editor.view.setText(word)
            editor.view.setSelection(0, word.length)
            keyboard.selectionChanged(0, word.length)
        }
        var found = false
        val deadline = android.os.SystemClock.elapsedRealtime() + 7000
        while (!found && android.os.SystemClock.elapsedRealtime() < deadline) {
            Thread.sleep(40)
            ui { found = keyboard.selectedForConversion == word }
        }
        check(found) { "No selection reading for $word" }
        ui {
            keyboard.convertSelection()
            expect(reading)
            keyboard.restoreSelection()
            expect(word)
            check(!keyboard.composing)
        }
        report.appendLine("Reconverted and restored $word")
    }

    private fun exercise() {
        field(0)
        keyboard.prefs.toolbarItems = listOf("dismiss", "emoji", "edit")
        keyboard.prefs.brandGearBadge = true
        val backup = PortableSettings.export(keyboard.prefs)
        val exported = org.json.JSONObject(backup)
        check(exported.getString("format") == "vime-settings-backup")
        val restored = PortableSettings.prepare(backup, emptySet())
        check(restored.settings.getInt("language") == 0)
        val shared = org.json.JSONObject(NativeEngine.call("settingsArchive", 1, backup)).getJSONObject("settings")
        check(shared.getJSONArray("vime.toolbarItems").toString() == """["emoji","edit","dismiss"]""")
        check(shared.getBoolean("vime.brandGearBadge"))
        keyboard.prefs.toolbarItems = ToolbarItems.defaults
        keyboard.prefs.brandGearBadge = false
        val defaults = PortableSettings.export(keyboard.prefs)
        check(keyboard.prefs.importBackupJson(backup))
        check(keyboard.prefs.toolbarItems == listOf("emoji", "edit", "dismiss") && keyboard.prefs.brandGearBadge)
        check(keyboard.prefs.importBackupJson(defaults))
        check(keyboard.prefs.toolbarItems == ToolbarItems.defaults && !keyboard.prefs.brandGearBadge)
        report.appendLine("Portable preferences, toolbar and default reset OK")
        keyboard.literal("𠮷")
        type("nihaoshijie")
        expect("𠮷nihaoshijie")
        check(editor.connection.setSelection(7, 7))
        keyboard.selectionChanged(7, 7, 2, 13)
        expect("𠮷nihaoshijie", 7)
        keyboard.deleteStepsBegin()
        keyboard.deleteStep(-2)
        expect("𠮷nihshijie", 5)
        check(keyboard.deleteStepsTaken == "ao")
        keyboard.deleteStep(2)
        expect("𠮷nihaoshijie", 7)
        check(keyboard.deleteStepsTaken.isEmpty())
        report.appendLine("Caret swipe deletion and restoration OK")
        keyboard.backspace()
        expect("𠮷nihashijie", 6)
        keyboard.type("i")
        expect("𠮷nihaishijie", 7)
        choose("你还")
        expect("𠮷你还shijie")
        choose("世界")
        expect("𠮷你还世界")
        check(!keyboard.composing)
        report.appendLine("Chinese caret and partial selection OK")

        field(0)
        type("v")
        "1234.56".forEach { keyboard.numberKey(it.toString()) }
        expect("v1234.56")
        choose("壹仟贰佰叁拾肆元伍角陆分")
        expect("壹仟贰佰叁拾肆元伍角陆分")
        field(0)
        type("ni")
        keyboard.numberKey("1")
        type("xy")
        expect("ni1xy")
        keyboard.deleteStepsBegin()
        keyboard.deleteStep(-3)
        expect("ni")
        keyboard.deleteStep(3)
        expect("ni1xy")
        choose("ni1xy")
        expect("ni1xy")
        check(!keyboard.composing)
        report.appendLine("Chinese amount and alphanumeric composition OK")

        keyboard.open(Panel.Symbols)
        val panels = checkNotNull(keyboard.catalogs)
        check(panels.symbols.first().items.size == 33 && panels.symbols.first().items.first() == "，")
        keyboard.open(Panel.Emoji)
        check(panels.emoji.map { it.name } == listOf("表情", "人物", "自然", "饮食", "出行", "活动", "物品", "旗帜"))
        check(panels.tones["👍"]?.size == 6 && panels.symbolVariants["?"] == listOf("¿"))
        keyboard.close()
        report.appendLine("Symbols, emoji pages and tone variants OK")

        field(0, 1)
        type("64426")
        keyboard.chooseSyllable("ni")
        keyboard.open(Panel.Candidates)
        keyboard.selectExpanded(keyboard.expanded.first { it.text == "你好" }.index)
        expect("你好")
        field(0, 2)
        check(keyboard.layoutKeys.hints["c"] == "ao")
        type("nihc")
        choose("你好")
        expect("你好")
        for ((scheme, code) in listOf("mspy" to "nihk", "pyjj" to "nihd", "flypy" to "nihc")) {
            keyboard.prefs.shuangpinScheme = scheme
            field(0, 2)
            check(keyboard.layoutKeys.semicolon == (scheme == "mspy"))
            type(code)
            choose("你好")
            expect("你好")
        }
        report.appendLine("Nine-key grid and live shuangpin scheme changes OK")
        field(0, 7)
        type("nei")
        keyboard.numberKey("5")
        type("houx")
        expect("nei5 hou2")
        choose("你好")
        expect("你好")
        report.appendLine("Cantonese mixed tone keys OK")

        keyboard.prefs.japaneseNumberForms = true
        field(1)
        check(keyboard.state.convertsNumbers)
        "123".forEach { keyboard.numberKey(it.toString()) }
        check(keyboard.state.numberForms == listOf("百二十三", "一二三", "壱百弐拾参"))
        keyboard.chooseNumberForm("壱百弐拾参")
        expect("壱百弐拾参")
        field(1)
        keyboard.numberKey("5")
        type("kiro")
        choose("5kg")
        expect("5kg")
        keyboard.prefs.japaneseNumberForms = false
        field(1)
        check(!keyboard.state.convertsNumbers)
        keyboard.numberKey("7")
        check(!keyboard.state.composing)
        expect("7")
        report.appendLine("Japanese numbers, units and direct digit input OK")
        field(1)
        type("nihongo")
        choose("日本語")
        expect("日本語")
        field(2)
        check(keyboard.layoutKeys.korean["q"] == listOf("ㅂ", "ㅃ"))
        "gksrmf".forEach { keyboard.letter(it.toString()) }
        expect("한글")
        keyboard.backspace()
        expect("한그")
        report.appendLine("Japanese conversion and Korean deletion OK")

        field(0)
        keyboard.toggleEnglish()
        check(keyboard.holds["a"]?.contains("æ") == true)
        type("hell")
        val letters = KeyOverlay()
        letters.letters['p'] = LetterSlot(Rect(0f, 0f, 100f, 100f), KeySpec(label = "p"))
        letters.letters['o'] = LetterSlot(Rect(100f, 0f, 200f, 100f), KeySpec(label = "o"))
        val center = checkNotNull(keyboard.resolveLetter(letters, 'p', Offset(50f, 50f), 100L))
        check(center.letter == 'p' && !center.corrected)
        val edge = Offset(99f, 50f)
        val hit = checkNotNull(keyboard.resolveLetter(letters, 'p', edge, 100L))
        check(hit.letter == 'o' && hit.corrected && hit.raw == 'p')
        keyboard.letter(hit.letter.toString())
        keyboard.letterTapDone(hit, edge)
        expect("hello")
        report.appendLine("Letter center and edge correction OK")
        field(0, password = true)
        type("nihao")
        expect("nihao")
        check(!keyboard.composing)
        report.appendLine("Direct input and password isolation OK")
        repeat(32) {
            field(0)
            type("nihao")
            keyboard.trimMemory()
            choose("你好")
            expect("你好")
        }
        report.appendLine("Repeated input fields and trim OK")
    }

    private fun resources() {
        val files = targetContext.assets.list("engine").orEmpty()
        if ("KoreanLexicon.bin" in files) {
            keyboard.prefs.phraseSuggestions = true
            field(2)
            type("ㅈㅓㅇㅁㅏㄹ")
            keyboard.space()
            expect("정말 ")
            choose("감사합니다")
            expect("정말 감사합니다 ")
            report.appendLine("Korean next word and spacing OK")
        }
        if ("vime_radical.dict.yaml" in files) {
            field(0)
            type("urener")
            choose("你")
            expect("你")
            report.appendLine("Chinese component lookup OK")
        }
        if ("KatakanaEnglish.tsv" in files) {
            field(1)
            type("computer")
            choose("コンピュータ")
            expect("コンピュータ")
            report.appendLine("Katakana English lookup OK")
        }
        if ("PinyinFalseFriends.tsv" in files) {
            field(1)
            type("shouzhi")
            check(keyboard.state.candidates.any { it.text == "手紙" && it.note == "信件" })
            report.appendLine("Japanese false friend note OK")
        }
    }

    // Exercise the version-aware API with a real editor connection. Legacy
    // KeyboardController tests above still use the original index-only calls.
    private fun transactions() {
        keyboard.prefs.chineseLanguageModel = false
        field(0)
        val old = org.json.JSONObject(NativeEngine.type("ni")).getLong("revision")
        val frame = org.json.JSONObject(NativeEngine.type("hao"))
        check(!NativeTransactions.freeze(old))
        check(NativeTransactions.select(0, old) == null && text.isEmpty())
        val revision = frame.getLong("revision")
        check(NativeTransactions.freeze(revision))
        val candidates = frame.getJSONArray("candidates")
        val index = (0 until candidates.length()).first { candidates.getJSONObject(it).getString("text") == "你好" }
        val selected = checkNotNull(NativeTransactions.select(index, revision))
        val edit = org.json.JSONObject(selected).getJSONArray("edits").getJSONObject(0)
        val accepted = editor.connection.commitText(edit.getString("insert"), 1)
        expect("你好")
        fun id() = kotlin.random.Random.nextLong(1, Long.MAX_VALUE)
        check(NativeTransactions.didApply(selected, accepted, ::id) == 0)
        check(NativeTransactions.didApply(selected, true, ::id) == 5)
        check(NativeTransactions.select(index, revision) == null)
        expect("你好")

        field(0)
        val next = org.json.JSONObject(NativeEngine.type("ni")).getLong("revision")
        val rejected = checkNotNull(NativeTransactions.select(0, next))
        check(NativeTransactions.didApply(rejected, false) { error("Rejected write") } == 0)
        check(NativeTransactions.didApply(rejected, true, ::id) == 5)
        field(0, password = true)
        val secret = org.json.JSONObject(NativeEngine.type("ni")).getLong("revision")
        val privateEdit = checkNotNull(NativeTransactions.select(0, secret))
        check(NativeTransactions.didApply(privateEdit, true) { error("Private write") } == null)
        report.appendLine("Revision-checked selection and applied learning OK")
    }

    private fun ranking(automatic: Boolean) {
        if (targetContext.assets.list("engine")?.contains("VimeJapaneseTokenizerV6.model") != true) return
        // Both paths use the same batch. Only the first request can reserve it.
        val expected = if (automatic) 5 /* VIME_STALE */ else 0
        ui {
            keyboard.prefs.chineseLanguageModel = automatic
            keyboard.prefs.japaneseRanking = automatic
        }
        fun revision() = org.json.JSONObject(NativeEngine.call("state", 0, "")).getLong("revision")
        fun request(revision: Long = revision()): Int {
            return org.json.JSONObject(NativeEngine.call("rankAsync", 5_000_000, revision.toString())).getInt("status")
        }
        for ((language, keys) in listOf(0 to "nihao", 1 to "ikitai")) {
            val done = java.util.concurrent.CountDownLatch(1)
            var error: Throwable? = null
            var original: ((String) -> Unit)? = null
            try {
                ui {
                    original = NativeEngine.listener
                    check(original != null)
                    // Hold the main looper until the old work has been invalidated.
                    field(0)
                    type("ni")
                    val old = revision()
                    check(request(old) == expected)
                    field(0, password = true)
                    check(request(old) == 7)
                    keyboard.trimMemory()
                    field(language)
                    type(keys)
                    val before = text
                    var calls = 0
                    NativeEngine.listener = { json ->
                        try {
                            check(android.os.Looper.myLooper() === android.os.Looper.getMainLooper())
                            check(++calls == 1) { "Unexpected duplicate update" }
                            val frame = org.json.JSONObject(json)
                            check(frame.getJSONArray("edits").length() == 0)
                            original?.invoke(json)
                            check(keyboard.state.candidates.first().text == if (language == 0) "你好" else "行きたい")
                            check(text == before || (language == 1 && keyboard.prefs.liveConversion))
                            // Calling back into JNI here must not deadlock.
                            check(org.json.JSONObject(NativeEngine.call("state", 0, "")).getLong("revision") ==
                                frame.getLong("revision"))
                        } catch (cause: Throwable) { error = cause }
                        finally { done.countDown() }
                    }
                    check(request() == expected)
                }
                check(done.await(8, java.util.concurrent.TimeUnit.SECONDS)) { "No model update for $keys" }
                error?.let { throw it }
            } finally { ui { NativeEngine.listener = original } }
        }
        report.appendLine("Automatic=$automatic: private-field cancellation, main-thread model delivery and JNI reentry OK")
    }

    override fun onStart() {
        var result = Activity.RESULT_CANCELED
        try {
            check(targetContext.packageName == "com.voltline.vime.nativeprobe")
            ui {
                editor = Field(targetContext)
                keyboard = KeyboardController(editor)
                keyboard.prefs.koreanInputEnabled = true
                keyboard.start()
            }
            val deadline = android.os.SystemClock.elapsedRealtime() + 90000
            var ready = false
            while (!ready) {
                check(android.os.SystemClock.elapsedRealtime() < deadline) { "Engine start timed out" }
                Thread.sleep(50)
                ui { ready = keyboard.ready }
            }
            ui { exercise() }
            ui { resources(); transactions() }
            ranking(automatic = false)
            ranking(automatic = true)
            selection(0, "你好", "nihao")
            selection(1, "日本語", "にほんご")
            report.appendLine("NATIVE PROBE PASSED")
            result = Activity.RESULT_OK
        } catch (failure: Throwable) {
            report.appendLine(failure.stackTraceToString())
        } finally {
            if (::keyboard.isInitialized) ui { keyboard.stop() }
            finish(result, Bundle().apply { putString("stream", report.toString()) })
        }
    }
}
