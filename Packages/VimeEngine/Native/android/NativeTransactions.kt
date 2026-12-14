package com.voltline.vime.engine

import org.json.JSONObject

/** Call from the same main-thread owner as NativeEngine. Keep the revision
 * from the displayed frame, including while a touch is in progress. */
object NativeTransactions {
    fun freeze(revision: Long): Boolean {
        require(revision > 0)
        return JSONObject(NativeEngine.call("rankFreeze", 0, revision.toString())).getInt("status") == 0
    }

    /** A discarded tap returns null and never produces an editor command. */
    fun select(index: Int, revision: Long, expanded: Boolean = false): String? {
        require(index >= 0 && revision > 0)
        val command = if (expanded) "selectExpanded" else "select"
        val json = NativeEngine.call(command, index, revision.toString())
        return json.takeIf { JSONObject(it).getInt("status") == 0 }
    }

    /** Report the outcome of the complete editor batch, including its marked
     * text. The returned status concerns learning only. Never reapply edits.
     * Allocate a unique positive event ID once per accepted edit. */
    fun didApply(json: String, accepted: Boolean, eventID: () -> Long): Int? {
        val frame = JSONObject(json)
        if (!frame.has("learningRevision") || frame.getInt("status") != 0 ||
            frame.getJSONArray("edits").length() == 0) return null
        val revision = frame.getLong("learningRevision")
        val reply = if (accepted) {
            val id = eventID()
            require(id > 0)
            NativeEngine.call("acknowledge", 0, "$revision:$id")
        } else NativeEngine.call("rejectLearning", 0, revision.toString())
        return JSONObject(reply).getInt("status")
    }
}
