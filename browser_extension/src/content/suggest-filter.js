/**
 * NexxPass: narrowing the open suggestion list as the person types, like the
 * browser's own autofill. Typing "wo" in an email field keeps
 * "work@example.com" and drops "old@example.com".
 *
 *  - Runs on the list the menu already has: what is typed never leaves the
 *    page (no message per keystroke).
 *  - Never used on password, one-time-code or card-number fields.
 *  - Order: the start of a value, then the start of a word in it, then
 *    anywhere in it. Case and accents are ignored ("e" matches "é").
 *
 * Pure functions: no DOM or chrome.* access, so they run under node too.
 */
// @ts-check
(function (root, factory) {
  const api = factory();
  root.NexxPassSuggestFilter = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(/** @type {any} */ (globalThis), function () {
  const NONE = -1;
  const PREFIX = 0;
  const WORD_START = 1;
  const ANYWHERE = 2;

  /**
   * Lower case without accents, keeping one character per character so a
   * position in the folded text is the same position in the original.
   * @param {unknown} text
   */
  function fold(text) {
    return Array.from(String(text ?? ''))
      .map((ch) => {
        const base = ch.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();
        return base.length === 1 ? base : ch.toLowerCase();
      })
      .join('');
  }

  /**
   * Where `query` occurs in `text`, and how good that is.
   * @param {unknown} text
   * @param {string} query
   * @returns {{ score: number, start: number }}
   */
  function locate(text, query) {
    const q = fold(query).trim();
    if (!q) return { score: PREFIX, start: 0 };
    const t = fold(text);
    if (t.startsWith(q)) return { score: PREFIX, start: 0 };
    let best = { score: NONE, start: -1 };
    let from = 0;
    for (;;) {
      const at = t.indexOf(q, from);
      if (at < 0) break;
      const before = t[at - 1];
      const wordStart = !/[\p{L}\p{N}]/u.test(before || '');
      if (wordStart) return { score: WORD_START, start: at };
      if (best.score === NONE) best = { score: ANYWHERE, start: at };
      from = at + 1;
    }
    return best;
  }

  /**
   * The best match over several values of one suggestion (username, title…).
   * @param {ReadonlyArray<unknown>} values
   * @param {string} query
   * @returns {{ score: number, valueIndex: number, start: number }}
   */
  function bestMatch(values, query) {
    let best = { score: NONE, valueIndex: -1, start: -1 };
    values.forEach((value, valueIndex) => {
      if (value == null || value === '') return;
      const m = locate(value, query);
      if (m.score === NONE) return;
      if (best.score === NONE || m.score < best.score) best = { ...m, valueIndex };
    });
    return best;
  }

  /**
   * The suggestions that match, best first; equal matches keep their order
   * (the vault's ranking: last used, exact site, favourites).
   * @template T
   * @param {ReadonlyArray<T>} items
   * @param {string} query
   * @param {(item: T) => ReadonlyArray<unknown>} valuesOf
   * @returns {Array<{ item: T, index: number, score: number, valueIndex: number, start: number }>}
   */
  function filter(items, query, valuesOf) {
    return items
      .map((item, index) => ({ item, index, ...bestMatch(valuesOf(item), query) }))
      .filter((m) => m.score !== NONE)
      .sort((a, b) => a.score - b.score || a.index - b.index);
  }

  /**
   * Whether the field already holds exactly one of the values: then there is
   * nothing left to suggest.
   * @param {ReadonlyArray<unknown>} values
   * @param {string} typed
   */
  function isExact(values, typed) {
    const t = fold(typed).trim();
    return Boolean(t) && values.some((v) => v != null && fold(v).trim() === t);
  }

  return { NONE, PREFIX, WORD_START, ANYWHERE, fold, locate, bestMatch, filter, isExact };
});
