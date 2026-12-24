/**
 * NexxPass: fields the user picked by hand on a site (KeePassXC's "choose
 * custom login fields", reached from the right-click menu).
 *
 * The page's DOM is rebuilt on every visit, so a field is remembered by the
 * attributes that stay put: id, then name, then autocomplete / placeholder /
 * aria-label. A field with none of them can be used on this page only.
 *
 * Stored in chrome.storage.local under STORAGE_KEY as
 *   { [host]: { username?: Fingerprint, password?: Fingerprint, updatedAt } }
 * Pure functions: no DOM or chrome.* access, so they run under node too.
 */
// @ts-check
(function (root, factory) {
  const api = factory();
  root.NexxPassFieldOverrides = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(/** @type {any} */ (globalThis), function () {
  const STORAGE_KEY = 'nexxpassFieldOverrides';
  /** @type {ReadonlyArray<ChosenRole>} */
  const ROLES = ['username', 'password'];
  /** Attributes besides id and name that identify a field, strongest first. */
  const LABEL_ATTRS = /** @type {const} */ (['autocomplete', 'placeholder', 'aria-label']);
  const MAX_HOSTS = 500;
  const MAX_ATTR = 200;

  /**
   * @param {FieldLike | null | undefined} el
   * @param {string} name
   * @returns {string}
   */
  const attr = (el, name) => {
    const v = el?.getAttribute?.(name);
    return typeof v === 'string' && v.trim() ? v.trim().slice(0, MAX_ATTR) : '';
  };

  // Ids and names some frameworks generate per render (":r3:", "input-1734…",
  // "mat-input-12") change between visits: don't remember them.
  /** @param {string} v */
  const looksGenerated = (v) =>
    /^:r[0-9a-z]+:$/i.test(v) || /\d{5,}/.test(v) || /^(mat-input|ember|react-select|downshift|headlessui)-/i.test(v) ||
    /^[0-9a-f]{8}-[0-9a-f]{4}-/i.test(v);

  /**
   * The stable attributes of an input, or null if it has none.
   * @param {FieldLike | null | undefined} el
   * @returns {FieldFingerprint | null}
   */
  function fingerprint(el) {
    /** @type {FieldFingerprint} */
    const fp = { type: (attr(el, 'type') || 'text').toLowerCase() };
    const id = attr(el, 'id');
    const name = attr(el, 'name');
    if (id && !looksGenerated(id)) fp.id = id;
    if (name && !looksGenerated(name)) fp.name = name;
    for (const a of LABEL_ATTRS) {
      const v = attr(el, a);
      if (v) fp[a] = v;
    }
    return fp.id || fp.name || fp.placeholder || fp['aria-label'] ? fp : null;
  }

  /**
   * Whether an input is the remembered field. The strongest attribute the
   * fingerprint has decides; type must agree unless one side is a password
   * field the page switched to text (the "show password" eye).
   * @param {FieldLike | null | undefined} el
   * @param {FieldFingerprint | null | undefined} fp
   * @returns {boolean}
   */
  function matches(el, fp) {
    if (!el || !fp) return false;
    const type = (attr(el, 'type') || 'text').toLowerCase();
    /** @type {(a: string, b: string) => boolean} */
    const showToggle = (a, b) => (a === 'password' && b === 'text') || (a === 'text' && b === 'password');
    if (type !== fp.type && !showToggle(type, fp.type)) return false;
    if (fp.id) return attr(el, 'id') === fp.id;
    if (fp.name) return attr(el, 'name') === fp.name;
    const keys = LABEL_ATTRS.filter((k) => fp[k]);
    return keys.length > 0 && keys.every((k) => attr(el, k) === fp[k]);
  }

  /**
   * A copy of `all` with `role` set to `fp` for `host`, oldest hosts dropped past MAX_HOSTS.
   * @param {FieldOverrides | null | undefined} all
   * @param {string} host
   * @param {string} role 'username' | 'password'; anything else changes nothing
   * @param {FieldFingerprint | null | undefined} fp
   * @param {number} [now]
   * @returns {FieldOverrides}
   */
  function remember(all, host, role, fp, now = Date.now()) {
    const chosen = ROLES.find((r) => r === role);
    if (!host || !chosen || !fp) return all || {};
    /** @type {FieldOverrides} */
    const next = { ...(all || {}) };
    next[host] = { ...(next[host] || {}), [chosen]: fp, updatedAt: now };
    // A field is either the username or the password, not both.
    const entry = next[host];
    for (const other of ROLES) {
      const existing = entry[other];
      if (other !== chosen && existing && sameField(existing, fp)) delete entry[other];
    }
    const hosts = Object.keys(next);
    if (hosts.length > MAX_HOSTS) {
      hosts.sort((a, b) => (next[a].updatedAt || 0) - (next[b].updatedAt || 0));
      for (const h of hosts.slice(0, hosts.length - MAX_HOSTS)) delete next[h];
    }
    return next;
  }

  /**
   * @param {FieldOverrides | null | undefined} all
   * @param {string} host
   * @returns {FieldOverrides}
   */
  function forget(all, host) {
    const next = { ...(all || {}) };
    delete next[host];
    return next;
  }

  /**
   * The fields chosen on `host`, ignoring anything malformed in storage.
   * @param {unknown} all
   * @param {string} host
   * @returns {{ username?: FieldFingerprint, password?: FieldFingerprint } | null}
   */
  function forHost(all, host) {
    const entry = all && typeof all === 'object'
      ? /** @type {Record<string, unknown>} */ (all)[host]
      : undefined;
    if (!entry || typeof entry !== 'object') return null;
    const fields = /** @type {Record<string, unknown>} */ (entry);
    /** @type {{ username?: FieldFingerprint, password?: FieldFingerprint }} */
    const out = {};
    for (const role of ROLES) {
      const fp = fields[role];
      if (fp && typeof fp === 'object') out[role] = /** @type {FieldFingerprint} */ (fp);
    }
    return Object.keys(out).length ? out : null;
  }

  /**
   * @param {FieldFingerprint} a
   * @param {FieldFingerprint} b
   */
  function sameField(a, b) {
    return /** @type {const} */ (['id', 'name', ...LABEL_ATTRS]).every((k) => (a[k] || '') === (b[k] || ''));
  }

  return { STORAGE_KEY, ROLES, MAX_HOSTS, fingerprint, matches, remember, forget, forHost };
});
