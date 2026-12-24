package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.TimeUnit

/** The limits that keep another app's view tree from crashing the service. */
class AutofillRequestGuardsTest {

    /** A walk shaped like the service's: depth first, children under the budget. */
    private fun walk(budget: WalkBudget, depth: Int, fanOut: Int, maxLevel: Int): Int {
        if (!budget.enter(depth)) return 0
        var seen = 1
        if (depth < maxLevel) repeat(fanOut) { seen += walk(budget, depth + 1, fanOut, maxLevel) }
        return seen
    }

    @Test
    fun `an ordinary form is walked whole`() {
        val budget = WalkBudget()
        val seen = walk(budget, depth = 1, fanOut = 3, maxLevel = 6) // 364 nodes
        assertEquals(364, seen)
        assertEquals(364, budget.nodes)
        assertFalse(budget.truncated)
    }

    @Test
    fun `a huge tree stops at the node cap`() {
        val budget = WalkBudget(maxNodes = 1_000)
        walk(budget, depth = 1, fanOut = 10, maxLevel = 5) // 11,111 nodes
        assertEquals(1_000, budget.nodes)
        assertTrue(budget.truncated)
    }

    @Test
    fun `a deep chain stops at the depth cap without overflowing`() {
        val budget = WalkBudget()
        walk(budget, depth = 1, fanOut = 1, maxLevel = 100_000)
        assertEquals(WalkBudget.MAX_DEPTH, budget.nodes)
        assertTrue(budget.truncated)
    }

    @Test
    fun `the worker has room for deep uncapped recursion`() {
        fun down(n: Int): Int = if (n == 0) 0 else 1 + down(n - 1)
        val executor = AutofillWorker.newExecutor("test-worker")
        try {
            // Far past what a default 512 KB–1 MB thread stack survives.
            val depth = executor.submit<Int> { down(60_000) }.get(30, TimeUnit.SECONDS)
            assertEquals(60_000, depth)
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun `outcome codes are distinct and log-safe`() {
        val codes = FillOutcome.values().map { it.code }
        assertEquals(codes.size, codes.toSet().size)
        assertTrue(codes.all { it.matches(Regex("[a-z-]+")) })
    }
}
