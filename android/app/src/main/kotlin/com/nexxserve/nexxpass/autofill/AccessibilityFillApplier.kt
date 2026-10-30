package com.nexxserve.nexxpass.autofill

import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityNodeInfo
import java.util.concurrent.atomic.AtomicReference

/**
 * Carries the detected form from the accessibility service to the point where
 * the user picks a record.
 *
 * The service and the picker activity are separate components that the framework
 * does not connect: there is no `Intent` the framework will hand back, and
 * putting a live `AccessibilityNodeInfo` in one is not an option because nodes
 * are invalidated the moment the event returns. So the form is parked here, and
 * the activity reads it back.
 *
 * A single slot is deliberate. There is one active window's form at a time, and
 * keeping a queue would only invite filling a form the user has already left.
 */
object AccessibilityFormQueue {

    private val current = AtomicReference<AccessibilityForm?>(null)
    private val main = Handler(Looper.getMainLooper())

    /** The form most recently detected, if any. */
    fun peek(): AccessibilityForm? = current.get()

    fun publish(form: AccessibilityForm?) {
        current.set(form)
    }

    fun clear() {
        current.set(null)
    }

    /**
     * Runs [block] on the main thread, where `AccessibilityNodeInfo` actions
     * must be issued.
     */
    fun onMain(block: () -> Unit) = main.post(block)
}

/**
 * Writes a picked record's values into a form found through the accessibility
 * tree.
 *
 * `AutofillService` fills by returning a `Dataset` and letting the framework
 * apply it, which is the only reason it can fill a field it does not hold a node
 * for. Here there is no framework involvement at all, so the text has to be set
 * directly — and it can only be set on a node that is still live, which is why
 * the form is re-parsed from the current tree rather than reused.
 */
object AccessibilityFillApplier {

    /** What a single field ended up holding. */
    data class Result(
        val filled: List<String>,
        val failed: List<String>,
    ) {
        val complete: Boolean get() = failed.isEmpty()
    }

    /**
     * Fills [values] (keyed by [AccessibilityForm.Role.target]) into the form
     * currently in [AccessibilityFormQueue].
     *
     * [resolve] is called per target and returns null when the vault holds no
     * value for it — a card with no security code, for instance. A null result
     * is not a failure: the field is simply left as the user typed it.
     *
     * A target whose field cannot be re-found is reported in [Result.failed]
     * rather than being written into some other field that happens to be at a
     * similar position.
     */
    fun fill(
        service: android.accessibilityservice.AccessibilityService?,
        resolve: (String) -> String?,
    ): Result {
        val form = AccessibilityFormQueue.peek() ?: return Result(emptyList(), emptyList())
        val root = service?.rootInActiveWindow
        if (root == null || root.packageName?.toString() != form.packageName) {
            return Result(emptyList(), form.fields.map { it.role.target })
        }

        val snapshot = AccessibilitySnapshotReader.snapshot(root) ?: return Result(
            emptyList(),
            form.fields.map { it.role.target },
        )
        val editable = snapshot.walk().filter { (_, node) -> node.isEditable }.toList()

        val filled = mutableListOf<String>()
        val failed = mutableListOf<String>()
        for (field in form.fields) {
            val value = resolve(field.role.target) ?: continue
            val entry = editable.getOrNull(field.index)
            if (entry == null || !matches(entry.second, field.fingerprint)) {
                failed += field.role.target
                continue
            }
            // The snapshot only proves the field is still where it was; the
            // write itself needs a live handle, so it is re-fetched.
            val live = liveNodeAt(root, entry.first)
            if (live == null || !live.isEditable) {
                failed += field.role.target
                continue
            }
            val argument = android.os.Bundle().apply {
                putCharSequence(
                    AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                    value,
                )
            }
            if (live.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, argument)) {
                filled += field.role.target
            } else {
                failed += field.role.target
            }
        }
        return Result(filled, failed)
    }

    private fun liveNodeAt(
        root: AccessibilityNodeInfo,
        path: List<Int>,
    ): AccessibilityNodeInfo? {
        var node: AccessibilityNodeInfo? = root
        for (index in path) {
            val children = node?.getChild(index) ?: return null
            node = children
        }
        return node
    }

    /**
     * True when the node found at the remembered position is the same field.
     *
     * The position is the identity; the id and hint are checked so a form that
     * has been rearranged does not receive another field's value.
     */
    private fun matches(
        node: AccessibilityNodeSnapshot,
        fingerprint: AccessibilityForm.Fingerprint,
    ): Boolean {
        val id = node.idEntry
        val hint = node.hint
        if (fingerprint.idEntry != null && id != null && id != fingerprint.idEntry) return false
        if (fingerprint.hint != null && hint != null && hint != fingerprint.hint) return false
        return true
    }
}
