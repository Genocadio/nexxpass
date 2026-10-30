package com.nexxserve.nexxpass.autofill

import android.view.accessibility.AccessibilityNodeInfo

/**
 * Copies a live `AccessibilityNodeInfo` tree into plain
 * [AccessibilityNodeSnapshot]s.
 *
 * The copy has to happen inside the accessibility callback. A node handle is
 * only valid until the event that produced it returns, so nothing downstream can
 * walk the tree itself — and the tree is walked again from scratch at fill time
 * anyway, because the app may have rebuilt it in between.
 */
internal object AccessibilitySnapshotReader {

    fun snapshot(root: AccessibilityNodeInfo?): AccessibilityNodeSnapshot? {
        if (root == null) return null
        val budget = intArrayOf(MAX_NODES)
        return snapshotNode(root, depth = 0, budget = budget)
    }

    private fun snapshotNode(
        node: AccessibilityNodeInfo,
        depth: Int,
        budget: IntArray,
    ): AccessibilityNodeSnapshot? {
        if (depth > MAX_DEPTH || budget[0] <= 0) return null
        budget[0]--
        val childCount = node.childCount
        val children = buildList {
            for (i in 0 until childCount) {
                if (budget[0] <= 0) break
                val child = node.getChild(i) ?: continue
                snapshotNode(child, depth + 1, budget)?.let(::add)
            }
        }
        return AccessibilityNodeSnapshot(
            isEditable = node.isEditable,
            className = node.className?.toString(),
            inputType = node.inputType,
            // The framework exposes no public accessor for a node's autofill
            // hints, so the hints-based heuristics in the classifiers cannot see
            // them here. id, hint text and input type carry the same signal for
            // the apps that need this fallback in the first place.
            autofillHints = null,
            idEntry = node.viewIdResourceName,
            hint = node.hintText?.toString(),
            contentDescription = node.contentDescription?.toString(),
            children = children,
        )
    }

    private const val MAX_DEPTH = 24
    private const val MAX_NODES = 512
}
