import com.voltline.vime.engine.NativeEngine;
import org.json.JSONObject;
import org.json.JSONArray;

// Compile against the client's unmodified Kotlin NativeEngine declaration.
// Runs with app_process on an isolated Android test device.
public final class AndroidHost {
    static JSONObject state(String json) throws Exception {
        JSONObject s = new JSONObject(json);
        if (s.getInt("status") != 0) throw new AssertionError(json);
        return s;
    }
    static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }
    static String commit(String json) throws Exception {
        return state(json).getJSONArray("edits").getJSONObject(0).getString("insert");
    }
    static void preedit(String json, String text, int caret) throws Exception {
        JSONObject s = state(json);
        check(s.getString("preedit").equals(text) && s.getInt("caret") == caret);
    }
    static int index(String json, String text) throws Exception {
        var items = state(json).getJSONArray("candidates");
        for (int i = 0; i < items.length(); ++i)
            if (items.getJSONObject(i).getString("text").equals(text)) return i;
        throw new AssertionError(text);
    }
    static JSONObject keys(String request) throws Exception {
        return new JSONObject(NativeEngine.call("keyInfo", 0, request));
    }
    static void observe(String doc, String context) throws Exception {
        var event = new JSONObject().put("before", context).put("after", "").put("doc",doc);
        state(NativeEngine.call("observeDocument", 0, event.toString()));
    }
    static void checkSwipeDeletion() throws Exception {
        state(NativeEngine.call("privateInput", 0, ""));
        String emoji = "👨‍👩‍👧‍👧";
        observe("test", "A🇨🇦" + emoji + "e\u0301");
        state(NativeEngine.call("deleteStepsBegin", 0, ""));
        JSONObject deleted = state(NativeEngine.call("deleteStep", -2, ""));
        check(deleted.getString("deleteTaken").equals(emoji + "e\u0301"));
        check(deleted.getJSONArray("edits").getJSONObject(0).getInt("delete") == 2);
        observe("test","A🇨🇦");
        check(commit(NativeEngine.call("deleteStep", 1, "")).equals(emoji));
        observe("test","A🇨🇦" + emoji);
        check(commit(NativeEngine.call("deleteStep", Integer.MAX_VALUE, "")).equals("e\u0301"));
        state(NativeEngine.call("deleteStep", Integer.MIN_VALUE, ""));
        observe("test","unrelated");
        check(state(NativeEngine.call("deleteStep", 1, "")).getJSONArray("edits").length() == 0);
        state(NativeEngine.call("deleteStepsBegin", 0, ""));
        state(NativeEngine.call("deleteStep", -2, ""));
        observe("newDoc","unrelat");
        check(state(NativeEngine.call("deleteStep", 1, "")).getJSONArray("edits").length() == 0);
        state(NativeEngine.type("nihaoshijie"));
        state(NativeEngine.call("moveCaret", 5, ""));
        state(NativeEngine.call("deleteStepsBegin", 0, ""));
        preedit(NativeEngine.call("deleteStep", -2, ""), "nihshijie", 3);
        preedit(NativeEngine.call("deleteStep", 2, ""), "nihaoshijie", 5);
        state(NativeEngine.startInput());
        observe("private", "secret");
        state(NativeEngine.call("deleteStepsBegin", 0, ""));
        check(state(NativeEngine.call("deleteStep", -2, "")).getJSONArray("edits").length() == 0);
    }
    static void checkKeys() throws Exception {
        var panels = new JSONObject(NativeEngine.call("catalogs", 0, ""));
        var emoji = panels.getJSONArray("emoji");
        check(emoji.length() == 8 && emoji.getJSONObject(1).getString("name").equals("人物"));
        check(panels.getJSONObject("tones").getJSONArray("👍").length() == 6);
        check(panels.getJSONArray("kaomoji").length() == 8);
        check(panels.getJSONArray("symbols").getJSONObject(0).getJSONArray("items").length() == 33);
        check(panels.getJSONObject("symbolVariants").getJSONArray("/").getString(0).equals("\\"));
        check(panels.toString().contains("🇹🇼"));
        state(NativeEngine.call("setPreferences", 0, "{\"bool\":{},\"region\":\"CN\"}"));
        check(!NativeEngine.call("catalogs", 0, "").contains("🇹🇼"));
        String custom = new JSONObject().put("swipes", new JSONObject()
                .put("q", "").put("w", "𠮷").put("e", "?")).toString();
        var zh = keys(custom);
        var symbols = zh.getJSONObject("swipes");
        check(!symbols.has("q") && symbols.getString("w").equals("𠮷") && symbols.getString("e").equals("？"));
        check(zh.getJSONObject("holds").getJSONArray("v").getString(3).equals("ǚ"));
        check(keys("{\"address\":true}").getJSONObject("swipes").getString("k").equals("\""));
        state(NativeEngine.setMode(0, 2));
        var flypy = keys("{}").getJSONObject("keys");
        check(!flypy.getBoolean("semicolon"));
        var hints = flypy.getJSONObject("hints");
        check(hints.getString("c").equals("ao") && hints.getString("k").equals("ing uai"));
        for (var item : new String[][] {{"ziranma","nihk"}, {"mspy","nihk"}, {"sogou","nihk"},
                                         {"abc","nihk"}, {"pyjj","nihd"}, {"flypy","nihc"}}) {
            var settings = new JSONObject().put("bool", new JSONObject())
                    .put("string", new JSONObject().put("vime.shuangpinScheme", item[0]));
            state(NativeEngine.call("setPreferences", 0, settings.toString()));
            var map = keys("{}").getJSONObject("keys");
            check(map.getBoolean("semicolon") == (item[0].equals("mspy") || item[0].equals("sogou")));
            check(map.getJSONObject("hints").getString(item[1].substring(3)).contains("ao"));
            String result = NativeEngine.type(item[1]);
            preedit(result, "ni hao", 6);
            check(index(result, "你好") == 0);
            state(NativeEngine.call("clearComposition", 0, ""));
        }
        state(NativeEngine.setMode(0, 7));
        preedit(NativeEngine.type("neixxhoux"), "nei5 hou2", 9);
        preedit(NativeEngine.call("setCaret", 3, ""), "nei5 hou2", 4);
        state(NativeEngine.call("clearComposition", 0, ""));
        state(NativeEngine.setMode(0, 3));
        var rows = keys("{}").getJSONObject("keys").getJSONArray("bopomofo");
        check(rows.length() == 4 && rows.getJSONArray(0).getString(2).equals("ˇ"));
        for (int layout : new int[]{4, 5, 6}) {
            state(NativeEngine.setMode(0, layout));
            var roots = keys("{}").getJSONObject("keys").getJSONObject("roots");
            check(roots.getString("a").equals(layout == 6 ? "工" : "日"));
            check(roots.has("z") == (layout != 6));
        }
        state(NativeEngine.setMode(1, 0));
        state(NativeEngine.call("setPreferences", 0,
            "{\"bool\":{\"vime.japaneseFullWidthSymbols\":false},\"string\":{\"vime.japanesePunctuation\":\"、．\"}}"));
        check(keys("{}").getString("period").equals("．"));
        check(keys("{}").getJSONObject("swipes").getString("a").equals("-"));
        check(commit(NativeEngine.kanaPunctuation(1)).equals("．"));
        state(NativeEngine.setMode(2, 0));
        var jamo = keys("{}").getJSONObject("keys").getJSONObject("korean");
        check(jamo.length() == 26 && jamo.getJSONArray("q").getString(1).equals("ㅃ"));
        state(NativeEngine.call("toggleEnglish", 0, ""));
        check(keys("{}").getJSONObject("holds").getJSONArray("a").getString(4).equals("æ"));
        state(NativeEngine.setMode(0, 0));
    }
    static JSONObject settings(int command, String data) throws Exception {
        return new JSONObject(NativeEngine.call("settingsArchive", command, data));
    }
    static void checkSettings(String dir) throws Exception {
        check(NativeEngine.start(dir,dir,dir));
        // Encoded by Foundation using KeyboardSettingsBackup.Archive v1.
        String apple = new String(java.util.Base64.getDecoder().decode(
            "eyJjcmVhdGVkIjoiMjAyNS0wMS0wMVQwMDowMDowMFoiLCJkZWZhdWx0U2V0dGluZ3MiOlsidmltZS5zb3VuZCIsInZp"
            + "bWUua2FuYUxheW91dCJdLCJmb3JtYXQiOiJ2aW1lLXNldHRpbmdzLWJhY2t1cCIsInNldHRpbmdzIjoiWW5Cc2FYTjBN"
            + "RERXQVFJREJBVUdCd2dKQ2dzTVduWnBiV1V1YzI5MWJtUmZFQkoyYVcxbExtbHVjSFYwVEdGdVozVmhaMlZmRUJGMmFX"
            + "MWxMbWhsYVdkb2RFWmhZM1J2Y2w1MmFXMWxMbXRsZVV4aGVXOTFkRnAyYVcxbExuUm9aVzFsWHhBUmRtbHRaUzV6YTJs"
            + "dVVtVjJhWE5wYjI0SldHcGhjR0Z1WlhObEl6XC94SHJoUjY0VWZUeEFwZXlKemQybHdaVk41YldKdmJITWlPbnNpWVNJ"
            + "Nkl2Q2dycmNpZlN3aWRtVnljMmx2YmlJNk1YMVdZM1Z6ZEc5dEVBUUlGU0ExU1ZoamQzaUJpcmE5QUFBQUFBQUFBUUVB"
            + "QUFBQUFBQUFEUUFBQUFBQUFBQUFBQUFBQUFBQUFMOD0iLCJ2ZXJzaW9uIjoxfQ=="), "UTF-8");
        var fromApple = settings(1, apple);
        var values = fromApple.getJSONObject("settings");
        check(values.getBoolean("vime.sound") && values.getString("vime.inputLanguage").equals("japanese"));
        check(values.getDouble("vime.heightFactor") == 1.07 && !values.has("vime.theme") && !values.has("vime.skinRevision"));
        check(values.getJSONObject("vime.keyLayout").getJSONObject("swipeSymbols").getString("a").equals("𠮷"));
        check(fromApple.getJSONArray("defaults").length() == 1 &&
              fromApple.getJSONArray("defaults").getString(0).equals("vime.kanaLayout"));
        values.put("vime.customSkinID","private").put("vime.numberSymbols",new JSONArray().put("€").put("%"));
        var toolbar = new JSONArray().put("emoji").put("edit").put("dismiss");
        values.put("vime.toolbarItems", toolbar).put("vime.brandGearBadge", true)
              .put("vime.deleteSwipeSwapped", true).put("vime.taiwanTraditional", false)
              .put("vime.clipboardSuggestions", true);
        var backup = settings(0, values.toString());
        check(backup.getString("format").equals("vime-settings-backup"));
        check(backup.has("japaneseDictionary") && backup.has("chineseDictionary"));
        var restored = settings(1, backup.toString()).getJSONObject("settings");
        check(restored.getJSONArray("vime.numberSymbols").getString(0).equals("€") && !restored.has("vime.customSkinID"));
        check(restored.getBoolean("vime.sound") && restored.getDouble("vime.heightFactor") == 1.07);
        check(restored.getJSONArray("vime.toolbarItems").toString().equals(toolbar.toString()));
        check(restored.getBoolean("vime.brandGearBadge") && restored.getBoolean("vime.deleteSwipeSwapped"));
        check(!restored.getBoolean("vime.taiwanTraditional") && !restored.has("vime.clipboardSuggestions"));
        check(backup.getString("settings").startsWith("YnBsaXN0MD"));
        var clear = new JSONObject().put("archive","{\"version\":1,\"entries\":[]}");
        check(dictionary("save","zh",clear).getBoolean("ok"));
        check(dictionary("save","ja",clear).getBoolean("ok"));
        var empty = new JSONObject();
        check(settings(1, backup.toString()).has("settings"));
        check(learned("summary","all",empty).getInt("dictionary") == 0);
        var bad = new JSONObject(backup.toString()).put("japaneseDictionary","YWJj");
        check(!settings(2,bad.toString()).has("settings"));
        check(learned("summary","all",empty).getInt("dictionary") == 0);
        check(settings(2, backup.toString()).has("settings"));
        check(settings(2, backup.toString()).has("settings"));
        check(learned("summary","all",empty).getInt("dictionary") == 3);
        check(!settings(2, backup.put("version",2).toString()).has("settings"));
    }
    static JSONObject dictionary(String op, String lang, JSONObject obj) throws Exception {
        return new JSONObject(NativeEngine.call("dictionary", 0, obj.put("op",op).put("lang",lang).toString()));
    }
    static void checkDictionary(String dir) throws Exception {
        var zh = new JSONObject().put("text", "测试短语").put("pinyin", "nihao");
        String assigned = java.util.UUID.randomUUID().toString().toUpperCase(java.util.Locale.ROOT);
        var ja = new JSONObject().put("id", assigned).put("surface", "試験").put("reading", "kana").put("kind", "shortcut");
        var archive = new JSONObject().put("version", 1).put("entries", new JSONArray().put(zh));
        var save = new JSONObject().put("archive", archive.toString());
        check(dictionary("save","zh",save).getBoolean("ok"));
        archive.put("entries", new JSONArray().put(ja));
        check(dictionary("save","ja",save.put("archive", archive.toString())).getBoolean("ok"));
        var empty = new JSONObject();
        var listed = dictionary("list","zh",empty).getJSONArray("entries");
        check(listed.length() == 1 && listed.getJSONObject(0).getString("pinyin").equals("ni hao"));
        var id = java.util.UUID.fromString(listed.getJSONObject(0).getString("id"));
        var row = dictionary("list","ja",empty).getJSONArray("entries").getJSONObject(0);
        check(row.getString("id").equals(assigned));
        check(row.getString("reading").equals("カナ") && row.getString("kind").equals("shortcut"));
        check(learned("summary", "all", empty).getInt("dictionary") == 2);
        var original = java.nio.file.Files.readAllBytes(java.nio.file.Path.of(dir,"native.vusr"));
        archive.put("entries", new JSONArray().put(zh).put(new JSONObject().put("text","坏").put("pinyin","!!!")));
        check(dictionary("save","zh",save.put("archive",archive.toString())).has("error"));
        check(java.util.Arrays.equals(original, java.nio.file.Files.readAllBytes(java.nio.file.Path.of(dir,"native.vusr"))));
        var temp = java.nio.file.Path.of(dir, "vime_dict_import_123.tmp");
        var out = java.nio.file.Path.of(dir, "vime_dict_export_456.txt");
        try {
            java.nio.file.Files.write(temp, "另一词\tni hao\n坏\tzzz\n".getBytes("UTF-8"));
            check(dictionary("import","zh",new JSONObject().put("path",temp.toString())).getInt("added") == 1);
            check(dictionary("export","ja",new JSONObject().put("format","mozc").put("path",out.toString())).getBoolean("ok"));
            check(new String(java.nio.file.Files.readAllBytes(out), "UTF-8").equals("かな\t試験\t短縮よみ\t\n"));
            var request = new JSONObject().put("path",temp.toString());
            java.nio.file.Files.write(temp, "にほん\t日本\t固有名詞\n".getBytes("Shift_JIS"));
            check(dictionary("import","ja",request).getInt("added") == 1);
            String xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
                + "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
                + "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
                + "<plist version=\"1.0\"><array><dict>\n<key>phrase</key><string>犬&amp;猫</string>"
                + "<key>shortcut</key><string>いぬ</string>\n</dict></array></plist>\n";
            java.nio.file.Files.write(temp, xml.getBytes("UTF-8"));
            check(dictionary("import","ja",request).getInt("added") == 1);
            var binary = java.util.Base64.getDecoder().decode("YnBsaXN0MDCiAQbSAgMEBVZwaHJhc2VYc2hvcnRjdXRjcyvYPdwxYjBtMFPRAwdUc2tpcAgLEBcgJywvAAAAAAAAAQEAAAAAAAAACAAAAAAAAAAAAAAAAAAAADQ=");
            java.nio.file.Files.write(temp, binary);
            var report = dictionary("import","ja",request);
            check(report.getInt("added") == 1 && report.getInt("skipped") == 1);
            check(dictionary("import","ja",request).getInt("added") == 0);
            String imported = dictionary("list","ja",empty).getJSONArray("entries").toString();
            check(imported.contains("猫🐱") && imported.contains("犬&猫") && imported.contains("日本"));
            byte[] saved = java.nio.file.Files.readAllBytes(java.nio.file.Path.of(dir,"native.vusr"));
            for (byte[] invalid : new byte[][] {
                    java.util.Arrays.copyOf(binary, binary.length - 1),
                    xml.replace("</array>", "").getBytes("UTF-8"),
                    xml.replace("<!DOCTYPE", "<!ENTITY x 'bad'><!DOCTYPE").getBytes("UTF-8"),
                    new byte[] {(byte)0x82, (byte)0xa0, 9, (byte)0x82}}) {
                java.nio.file.Files.write(temp, invalid);
                check(dictionary("import","ja",request).has("error"));
                check(java.util.Arrays.equals(saved, java.nio.file.Files.readAllBytes(java.nio.file.Path.of(dir,"native.vusr"))));
            }
            archive.put("entries", new JSONArray().put(ja));
            check(dictionary("save","ja",save.put("archive",archive.toString())).getBoolean("ok"));
            check(dictionary("export","zh",new JSONObject().put("path",out.toString())).has("error"));
            check(dictionary("export","zh",new JSONObject().put("path",dir+"/native.vusr")).has("error"));
        } finally {
            java.nio.file.Files.deleteIfExists(temp);
            java.nio.file.Files.deleteIfExists(out);
        }
        check(NativeEngine.start(dir,dir,dir));
        check(dictionary("list","ja",empty).getJSONArray("entries").getJSONObject(0).getString("id").equals(assigned));
        check(dictionary("list","zh",empty).getJSONArray("entries").toString().contains(id.toString().toUpperCase()));
        state(NativeEngine.call("privateInput",0,""));
        index(NativeEngine.type("nh"), "测试短语");
        state(NativeEngine.call("clearComposition",0,""));
        state(NativeEngine.setMode(1,0));
        index(NativeEngine.type("kana"), "試験");
        state(NativeEngine.startInput());
        check(dictionary("list","zh",empty).has("error"));
    }
    static JSONObject learned(String op, String lang, JSONObject extra) throws Exception {
        return new JSONObject(NativeEngine.call("learned", 0, extra.put("lang", lang).put("op", op).toString()));
    }
    static void checkLearned(String dir) throws Exception {
        var empty = new JSONObject();
        check(learned("list", "zh", empty).has("error")); // private input field
        check(NativeEngine.start(dir, dir, dir));
        check(learned("clear", "all", empty).getBoolean("ok"));
        check(!java.nio.file.Files.exists(java.nio.file.Path.of(dir, "native.vusr.touch")));
        var raw = "你好\tnihao\t12\n坏\tzzz\t1\n";
        var data = new JSONObject().put("data", java.util.Base64.getEncoder().encodeToString(raw.getBytes("UTF-8")));
        var imported = learned("import", "zh", data);
        check(imported.getInt("added") == 1 && imported.getInt("skipped") == 1);
        check(learned("import", "zh", data).getInt("added") == 0);
        check(learned("import", "zh", new JSONObject().put("data", "???")).has("error"));
        var summary = learned("summary", "all", empty);
        check(!summary.has("entries") && summary.getInt("learned") == 1 && !summary.toString().contains("你好"));
        var row = learned("list", "zh", empty).getJSONArray("entries").getJSONObject(0);
        check(row.getString("reading").equals("ni hao") && row.getInt("count") == 12);
        var exported = learned("export", "zh", empty).getString("data");
        check(new String(java.util.Base64.getDecoder().decode(exported), "UTF-8").endsWith("你好\tni hao\t12\n"));
        check(learned("clear", "ja", empty).getBoolean("ok"));
        check(learned("forget", "zh", row).getBoolean("ok"));
        check(learned("forget", "zh", row).has("error"));
        check(learned("list", "zh", empty).getJSONArray("entries").length() == 0);
    }
    static void checkTouch(String dir) throws Exception {
        var path = java.nio.file.Path.of(dir, "native.vusr.touch");
        var keys = new JSONArray();
        for (int i = 0; i < 2; i++) keys.put(new JSONObject().put("l", i == 0 ? "p" : "o")
            .put("x", i * 100).put("y", 0).put("w", 100).put("h", 100));
        var probe = new JSONObject().put("x", 99).put("y", 50).put("touched", "p").put("keys", keys)
            .put("bucket", "portrait").put("iki", 100).put("prior", true);
        var sample = new JSONObject().put("x", 105).put("y", 50).put("letter", "o").put("raw", "o")
            .put("body", new JSONArray("[100,0,100,100]")).put("bucket", "portrait");
        check(NativeEngine.call("resolveLetterTap", 0, probe.toString()).equals("{}"));
        NativeEngine.call("letterTapDone", 0, sample.toString());
        state(NativeEngine.space());
        state(NativeEngine.call("flushCalibration", 0, ""));
        check(!java.nio.file.Files.exists(path));
        state(NativeEngine.call("privateInput", 0, ""));
        state(NativeEngine.call("toggleEnglish", 0, ""));
        state(NativeEngine.type("hell"));
        var resolved = new JSONObject(NativeEngine.call("resolveLetterTap", 0, probe.toString()));
        check(resolved.getString("letter").equals("o") && resolved.getBoolean("corrected"));
        probe.put("x", 50);
        check(new JSONObject(NativeEngine.call("resolveLetterTap", 0, probe.toString())).getString("letter").equals("p"));
        state(NativeEngine.space());
        probe.put("x", 99).put("prior", false);
        for (int i = 0; i < 20; i++) {
            NativeEngine.call("letterTapDone", 0, sample.toString());
            state(NativeEngine.space());
        }
        state(NativeEngine.call("flushCalibration", 0, ""));
        var trained = java.nio.file.Files.readAllBytes(path);
        check(trained.length == 28);
        check(NativeEngine.start(dir, dir, dir));
        state(NativeEngine.call("privateInput", 0, ""));
        check(new JSONObject(NativeEngine.call("resolveLetterTap", 0, probe.toString())).getBoolean("calibrated"));
        for (String bucket : new String[]{"oneHandedLeft", "oneHandedRight", "landscape"}) {
            probe.put("bucket", bucket);
            check(!new JSONObject(NativeEngine.call("resolveLetterTap", 0, probe.toString())).getBoolean("calibrated"));
        }
        check(NativeEngine.call("resolveLetterTap", 0, "{\"touched\":\"p\"}").equals("{}"));
        state(NativeEngine.startInput());
        NativeEngine.call("letterTapDone", 0, sample.toString());
        state(NativeEngine.space());
        state(NativeEngine.call("flushCalibration", 0, ""));
        check(java.util.Arrays.equals(trained, java.nio.file.Files.readAllBytes(path)));
    }
    static void checkGlide() throws Exception {
        var keys = new JSONObject();
        int row = 0;
        for (String letters : new String[]{"qwertyuiop", "asdfghjkl", "zxcvbnm"}) {
            double x = new double[]{11.5, 12.0, 13.0}[row];
            for (char letter : letters.toCharArray())
                keys.put(String.valueOf(letter), new JSONArray().put(40 * x++).put(65 * (row + 2)));
            row++;
        }
        var points = new JSONArray();
        for (char letter : "hello".toCharArray()) points.put(keys.get(String.valueOf(letter)));
        var request = new JSONObject().put("keys", keys).put("points", points)
                .put("size", new JSONArray().put(40).put(65));
        var words = new JSONObject(NativeEngine.call("glide", 0, request.toString())).getJSONArray("words");
        check(words.getString(0).equals("hello") && words.length() <= 5);
        check(NativeEngine.call("glide", 0, "{").equals("{}"));
        check(NativeEngine.call("glide", 0, request.put("size", new JSONArray()).toString()).equals("{}"));
    }
    public static void main(String[] args) {
        // app_process sends uncaught exceptions to logcat and only prints "Killed".
        try { exercise(args); }
        catch (Throwable failure) {
            failure.printStackTrace(System.err);
            System.exit(1);
        }
    }
    static void exercise(String[] args) throws Exception {
        long start = System.nanoTime();
        check(NativeEngine.start(args[0], args[0], args[0]));
        long ready = System.nanoTime();
        check(new java.io.File(args[0], "vime-native.validation").isFile());
        check(NativeEngine.start(args[0], args[0], args[0]));
        long reopened = System.nanoTime();
        System.out.println("Validation " + (ready - start) / 1000 + " us, reopen " + (reopened - ready) / 1000 + " us");
        state(NativeEngine.setMode(0, 0));
        state(NativeEngine.startInput());
        var math = new JSONObject(NativeEngine.call("calculation", 0, "上行\n合計は ２００×１０％＝"));
        check(math.getString("expression").equals("２００×１０％＝"));
        check(math.getString("result").equals("20") && math.getString("equation").equals("２００×１０％＝20"));
        for (String invalid : new String[]{"2026/12/6", "123-4567-8901", "A1+2", "2/0", "1+2 "})
            check(NativeEngine.call("calculation", 0, invalid).equals("{}"));
        state(NativeEngine.type("ni"));
        check(new JSONObject(NativeEngine.call("rankBegin", 1000000, "")).getInt("status") == 7);
        state(NativeEngine.startInput());
        state(NativeEngine.call("privateInput", 0, ""));
        var unranked = state(NativeEngine.type("ni"));
        var batch = state(NativeEngine.call("rankBegin", 1000000, ""));
        check(batch.getLong("revision") == unranked.getLong("revision"));
        String adjustments = batch.getLong("revision") + ":0,-50000" + ",0".repeat(batch.getInt("rankCount") - 2);
        var reordered = state(NativeEngine.call("rankFinish", 0, adjustments));
        check(reordered.getJSONArray("edits").length() == 0);
        check(reordered.getJSONArray("candidates").getJSONObject(0).getString("text").equals(
            unranked.getJSONArray("candidates").getJSONObject(1).getString("text")));
        check(new JSONObject(NativeEngine.call("rankFinish", 0, adjustments)).getInt("status") == 5);
        state(NativeEngine.startInput());
        checkTouch(args[0]);
        checkSwipeDeletion();
        checkKeys();
        var prefs = new JSONObject();
        var config = new JSONObject().put("bool", prefs);
        prefs.put("vime.fuzzyRetroflex", true).put("vime.fullWidthSpace", true);
        state(NativeEngine.call("setPreferences", 0, config.toString()));
        String fuzzy = NativeEngine.type("zongguo");
        check((state(fuzzy).getJSONArray("candidates").getJSONObject(index(fuzzy, "中国")).getInt("flags") & 8) != 0);
        state(NativeEngine.call("setCaret", 3, ""));
        prefs.put("vime.fuzzyRetroflex", false);
        preedit(NativeEngine.call("setPreferences", 0, config.toString()), "zongguo", 3);
        check("{}".equals(NativeEngine.call("setPreferences", 0, "{}")));
        state(NativeEngine.call("clearComposition", 0, ""));
        var exact = state(NativeEngine.type("zongguo")).getJSONArray("candidates");
        for (int i = 0; i < exact.length(); i++) check((exact.getJSONObject(i).getInt("flags") & 8) == 0);
        state(NativeEngine.call("clearComposition", 0, ""));
        state(NativeEngine.setMode(1, 0));
        check(commit(NativeEngine.space()).equals("　"));
        check(commit(NativeEngine.call("spaceAlternate", 0, "")).equals(" "));
        state(NativeEngine.setMode(0, 0));
        prefs.put("vime.traditionalChinese", true);
        check(state(NativeEngine.call("setPreferences", 0, config.toString())).getBoolean("traditional"));
        prefs.put("vime.traditionalChinese", false).put("vime.fullWidthSpace", false);
        check(!state(NativeEngine.call("setPreferences", 0, config.toString())).getBoolean("traditional"));
        var store = new java.io.File(args[0], "native.vusr");
        state(NativeEngine.call("privateInput", 0, ""));
        JSONObject chosen = state(NativeEngine.select(index(NativeEngine.type("nihao"), "你好")));
        check(chosen.has("learningRevision") && !store.exists());
        String ack = chosen.getLong("learningRevision") + ":1234";
        state(NativeEngine.call("acknowledge", 0, ack));
        check(store.isFile());
        check(new JSONObject(NativeEngine.call("acknowledge", 0, ack)).getInt("status") == 5);
        state(NativeEngine.type("nihao"));
        String beforeHao = NativeEngine.call("setCaret", 2, "");
        var held = state(NativeEngine.select(index(beforeHao, "你")));
        check(held.getString("preedit").equals("你hao") && held.getJSONArray("edits").length() == 0);
        check(!held.has("learningRevision"));
        var combined = state(NativeEngine.select(index(held.toString(), "好")));
        check(combined.getJSONArray("edits").getJSONObject(0).getString("insert").equals("你好"));
        check(combined.has("learningRevision"));
        state(NativeEngine.call("rejectLearning", 0, combined.getString("learningRevision")));
        var prior = java.nio.file.Files.readAllBytes(store.toPath());
        state(NativeEngine.startInput());
        state(NativeEngine.type("nihao"));
        check(!state(NativeEngine.call("candidateActions", 0, "")).has("forget"));
        check(!state(NativeEngine.select(0)).has("learningRevision"));
        check(java.util.Arrays.equals(prior, java.nio.file.Files.readAllBytes(store.toPath())));
        state(NativeEngine.call("privateInput", 0, ""));
        state(NativeEngine.type("nihao"));
        check(state(NativeEngine.call("candidateActions", 0, "")).getString("forget").equals("你好"));
        state(NativeEngine.call("forgetCandidate", 0, ""));
        state(NativeEngine.startInput());
        state(NativeEngine.call("privateInput", 0, ""));
        state(NativeEngine.type("nihao"));
        check(!state(NativeEngine.call("candidateActions", 0, "")).has("forget"));
        state(NativeEngine.startInput());
        var selection = new JSONObject().put("text", "你好").toString();
        check(NativeEngine.call("selectionReading", 0, selection).equals("{}"));
        state(NativeEngine.call("privateInput", 0, ""));
        state(NativeEngine.setMode(0, 0));
        state(NativeEngine.startInput());
        check(NativeEngine.call("hanReading", 0, "你好").equals("你好\nnihao"));
        check(state(NativeEngine.call("selectionReading", 0, selection)).getString("reading").equals("ni hao"));
        preedit(NativeEngine.call("selectionReading", 1, selection), "nihao", 5);
        check(commit(NativeEngine.call("restoreSelection", 0, "你好")).equals("你好"));
        state(NativeEngine.startInput());
        check(NativeEngine.call("selectionReading", 1, selection).equals("{}"));
        NativeEngine.setLeftContext("𠮷");
        state(NativeEngine.hostChanged(""));
        preedit(NativeEngine.type("nihaoshijie"), "nihaoshijie", 11);
        preedit(NativeEngine.call("setCaret", 5, ""), "nihaoshijie", 5);
        preedit(NativeEngine.backspace(), "nihashijie", 4);
        preedit(NativeEngine.select(index(NativeEngine.type("i"), "你还")), "你还shijie", 8);
        preedit(NativeEngine.call("moveCaret", 0, ""), "你还shijie", 2);
        String suffix = NativeEngine.call("moveCaret", 8, "");
        check(commit(NativeEngine.select(index(suffix, "世界"))).equals("你还世界"));
        check(commit(NativeEngine.insertLiteral("𠮷👩‍💻\"\\\n")).equals("𠮷👩‍💻\"\\\n"));
        state(NativeEngine.type("nihao"));
        JSONObject grid = state(NativeEngine.call("expandedCandidates", 1, ""));
        check(grid.getJSONArray("candidates").length() == 1);
        check(state(NativeEngine.call("candidateActions", 0, "expanded"))
                .getJSONArray("characters").getString(1).equals("好"));
        JSONObject search = state(NativeEngine.call("emojiSearch", 0, "neko"));
        check(search.getString("reading").equals("ねこ") && search.getJSONArray("results").length() > 0);
        check(commit(NativeEngine.call("chooseCharacter", 0, "expanded:0")).equals("你"));
        state(NativeEngine.type("ni"));
        state(NativeEngine.call("expandedCandidates", 300, ""));
        state(NativeEngine.type("hao"));
        check(new JSONObject(NativeEngine.call("selectExpanded", 0, "")).getInt("status") == 5);
        preedit(NativeEngine.call("state", 0, ""), "nihao", 5);
        state(NativeEngine.startInput());
        state(NativeEngine.setMode(0, 1));
        state(NativeEngine.type("64426"));
        var nextSyllable = state(NativeEngine.chooseSyllable("ni"));
        check(nextSyllable.getString("lockedSyllables").equals("ni"));
        check(nextSyllable.getJSONArray("syllables").getString(0).equals(nextSyllable.getString("syllable")));
        check(state(NativeEngine.chooseSyllable("hao")).getString("lockedSyllables").equals("ni hao"));
        check(commit(NativeEngine.space()).equals("你好"));
        state(NativeEngine.type("64"));
        preedit(NativeEngine.startInput(), "", 0);
        check(new JSONObject(NativeEngine.select(0)).getJSONArray("edits").length() == 0);
        state(NativeEngine.setMode(1, 0));
        state(NativeEngine.call("privateInput", 0, ""));
        check(NativeEngine.call("kanaReading", 0, "日本語").equals("にほんご"));
        preedit(NativeEngine.call("selectionReading", 1, "{\"text\":\"日本語\"}"), "にほんご", 4);
        check(commit(NativeEngine.select(0)).equals("日本語"));
        state(NativeEngine.call("observeDocument", 0, "{\"before\":\"日本語\"}"));
        preedit(NativeEngine.call("reconvertCommit", 0, ""), "にほんご", 4);
        state(NativeEngine.startInput());
        preedit(NativeEngine.kana(1, 0), "か", 1);
        preedit(NativeEngine.kanaModifier(), "が", 1);
        state(NativeEngine.call("clearComposition", 0, ""));
        state(NativeEngine.type("kyou"));
        check(state(NativeEngine.call("adjustRange", -1, "")).getString("range").equals("きょ｜う"));
        check(state(NativeEngine.call("adjustRange", 1, "")).getString("range").equals("きょう｜"));
        state(NativeEngine.call("clearComposition", 0, ""));
        state(NativeEngine.type("nihongo"));
        state(NativeEngine.space());
        check(commit(NativeEngine.enter()).equals("日本語"));
        check(commit(NativeEngine.kanaPunctuation(1)).equals("。"));
        state(NativeEngine.setMode(2, 0));
        preedit(NativeEngine.type("ㅎㅏㄴㄱㅡㄹ"), "한글", 2);
        preedit(NativeEngine.backspace(), "한그", 2);
        check(commit(NativeEngine.confirm()).equals("한그"));
        preedit(NativeEngine.call("cheonjiin", 0, "ㄱ"), "ㄱ", 1);
        preedit(NativeEngine.call("cheonjiin", 0, "ㄱ"), "ㅋ", 1);
        state(NativeEngine.call("cheonjiinNext", 0, ""));
        preedit(NativeEngine.call("cheonjiin", 0, "ㄱ"), "ㅋㄱ", 2);
        state(NativeEngine.call("cheonjiinPunctuation", 0, ""));
        var cycle = state(NativeEngine.call("cheonjiinPunctuation", 0, "")).getJSONArray("edits");
        check(cycle.getJSONObject(0).getInt("delete") == 1 && cycle.getJSONObject(1).getString("insert").equals(","));
        check(NativeEngine.call("contraction", 0, "Dont").equals("Don't"));
        check(NativeEngine.call("contraction", 0, "cant").isEmpty());
        check(state(NativeEngine.call("englishWord", 0, "Hel")).getJSONArray("completions").length() > 0);
        state(NativeEngine.call("toggleEnglish", 0, ""));
        check(commit(NativeEngine.type("Hello")).equals("Hello"));
        checkGlide();
        state(NativeEngine.call("handleMemoryPressure", 0, ""));
        preedit(NativeEngine.startInput(), "", 0);
        checkLearned(args[0]);
        checkDictionary(args[0]);
        checkSettings(args[0]);
        System.out.println("AndroidHost OK");
    }
}
