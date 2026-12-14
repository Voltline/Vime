import CVimeEngine
import Foundation

// Read the dictionary once. All sessions share the same native index.
let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
var dictionary: OpaquePointer?
let status = bytes.withUnsafeBytes { buffer in
    vime_dictionary_open(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, &dictionary)
}
precondition(status == VIME_OK)
defer { vime_dictionary_close(dictionary) }

func convert(_ language: Int, _ keys: String, range: UInt32) -> (String, String) {
    var session: OpaquePointer?
    precondition(vime_session_create(dictionary, UInt32(language), &session) == VIME_OK)
    defer { vime_session_destroy(session) }
    precondition(vime_type(session, keys, keys.utf8.count) == VIME_OK)
    precondition(vime_set_range(session, range) == VIME_OK)
    var choice = vime_candidate()
    precondition(vime_candidate_at(session, 0, &choice) == VIME_OK)
    var commit: UnsafePointer<CChar>?
    precondition(vime_select(session, choice.revision, choice.index, &commit) == VIME_OK)
    return (String(cString: commit!), String(cString: vime_preedit(session)))
}

let chinese = convert(VIME_ZH, "nihao", range: 2)
let japanese = convert(VIME_JA, "かなへんかん", range: 2)
precondition(chinese == ("你", "hao"))
precondition(japanese == ("仮名", "へんかん"))
print(chinese.0, chinese.1)
print(japanese.0, japanese.1)
