package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The two dataset caps, and the arithmetic that keeps the app's own rows
 * reachable inside them.
 *
 * These are the numbers NexxPass is measured against Bitwarden on, so they are
 * asserted literally: a silent "optimisation" that collapsed them back into
 * one constant is exactly the regression this file exists to catch.
 */
class AutofillDatasetLimitsTest {

    @Test
    fun `the caps match the two limits Bitwarden keeps separate`() {
        // MAX_FILLED_PARTITIONS_COUNT
        assertEquals(20, AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
        // MAX_INLINE_SUGGESTION_COUNT
        assertEquals(5, AutofillDatasetLimits.MAX_INLINE_DATASETS)
    }

    @Test
    fun `an IME that published no specs leaves nothing for records`() {
        // No specs means no inline presentation at all. Records still get
        // dropdown rows, so this is 0 chips and not 0 records.
        assertEquals(0, AutofillDatasetLimits.inlineSpecCount(0))
    }

    @Test
    fun `a single spec is the search row and is never given to a record`() {
        // The one and only spec is "Search NexxPass". Handing it to a record
        // would replace the only way to reach the rest of the vault.
        assertEquals(0, AutofillDatasetLimits.inlineSpecCount(1))
    }

    @Test
    fun `a negative or nonsense spec count cannot produce a negative limit`() {
        assertEquals(0, AutofillDatasetLimits.inlineSpecCount(-1))
        assertEquals(0, AutofillDatasetLimits.inlineSpecCount(-100))
    }

    @Test
    fun `the search row is always reserved from the end of the spec list`() {
        // 4 specs - 1 reserved = 3 chips.
        assertEquals(3, AutofillDatasetLimits.inlineSpecCount(4))
    }

    @Test
    fun `the generate row is reserved only when there is no record to fill`() {
        // 4 specs with generate: 4 - 2 = 2 chips.
        assertEquals(
            2,
            AutofillDatasetLimits.inlineSpecCount(4, hasReservedExtra = true)
        )
        // The same IME without generate gives records the extra spec back.
        assertEquals(
            3,
            AutofillDatasetLimits.inlineSpecCount(4, hasReservedExtra = false)
        )
    }

    @Test
    fun `the inline cap binds before the spec list does`() {
        // An IME that published 20 specs is unusual but the framework allows
        // it. The chips still stop at 5, and the dropdown rows are unaffected —
        // this is the whole point of the two limits being separate.
        assertEquals(5, AutofillDatasetLimits.inlineSpecCount(20))
        assertEquals(5, AutofillDatasetLimits.inlineSpecCount(20, hasReservedExtra = true))
        assertEquals(5, AutofillDatasetLimits.inlineSpecCount(100))
        assertEquals(20, AutofillDatasetLimits.dropdownDatasetCount(20))
        assertEquals(20, AutofillDatasetLimits.dropdownDatasetCount(100))
    }

    @Test
    fun `a vault smaller than the cap is not padded`() {
        // 2 specs with generate: both reserved, nothing left for a record.
        assertEquals(0, AutofillDatasetLimits.inlineSpecCount(2, hasReservedExtra = true))
        // 3 specs with generate: exactly one chip.
        assertEquals(1, AutofillDatasetLimits.inlineSpecCount(3, hasReservedExtra = true))
        assertEquals(2, AutofillDatasetLimits.dropdownDatasetCount(2))
        assertEquals(0, AutofillDatasetLimits.dropdownDatasetCount(0))
    }

    @Test
    fun `a record that runs out of specs keeps its dropdown row`() {
        // 3 chips available but 8 records matched: the cap is on *chips*, so
        // every record still appears in the dropdown the user can open. This
        // is why the two limits are separate functions rather than one count.
        val records = 8
        val chips = AutofillDatasetLimits.inlineSpecCount(4)
        assertEquals(3, chips)
        assertEquals(records, AutofillDatasetLimits.dropdownDatasetCount(records))
    }

    @Test
    fun `the dropdown cap bounds a long vault`() {
        // 30 logins: 20 rows, and the 10 beyond are reachable via the search
        // row rather than dropped.
        assertEquals(20, AutofillDatasetLimits.dropdownDatasetCount(30))
    }
}
