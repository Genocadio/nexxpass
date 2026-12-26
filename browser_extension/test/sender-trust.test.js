// The background decides the site from the browser's sender record, and only
// fills entries it offered to that tab and frame.
const assert = require('node:assert/strict');
const T = require('../src/lib/sender-trust');

const EXT = 'chrome-extension://abc/';

// Extension pages vs content scripts
assert.equal(T.isExtensionPageSender({ url: `${EXT}src/popup/popup.html` }, EXT), true);
assert.equal(T.isExtensionPageSender({ url: 'https://evil.example/', tab: { id: 1 } }, EXT), false);
assert.equal(T.isExtensionPageSender({ url: 'https://evil.example/?x=chrome-extension://abc/' }, EXT), false);
assert.equal(T.isExtensionPageSender({}, EXT), false);
for (const type of ['searchCredentials', 'getVaultMetadata', 'getTotpCode', 'lockVault', 'authorizeFill']) {
  assert.ok(T.EXTENSION_PAGE_ONLY.has(type), type);
}
assert.ok(!T.EXTENSION_PAGE_ONLY.has('getCredentialForFill'));

// Site comes from the sender, normalised
assert.equal(T.senderHost({ url: 'https://Login.Example.com./path' }), 'login.example.com');
assert.equal(T.senderHost({ url: 'about:blank', origin: 'https://example.com' }), 'example.com');
assert.equal(T.senderHost({ url: 'chrome://settings' }), '');
assert.equal(T.senderHost({ url: 'about:blank', origin: 'null' }), '');
assert.equal(T.senderHostWithPort({ url: 'http://localhost:3000/login' }), 'localhost:3000');
assert.equal(T.senderHostWithPort({ url: 'http://127.0.0.1:8080/admin' }), '127.0.0.1:8080');
assert.equal(T.senderHostWithPort({ url: 'https://example.com:443/login' }), 'example.com');
assert.equal(T.senderHostWithPort({ url: 'http://example.com:80/login' }), 'example.com');

// Same origin as the top page
assert.equal(T.isSameOriginAsTop({ frameId: 0, url: 'https://a.com/' }), true);
assert.equal(T.isSameOriginAsTop({ frameId: 3, url: 'https://a.com/f', tab: { url: 'https://a.com/' } }), true);
assert.equal(T.isSameOriginAsTop({ frameId: 3, url: 'https://ads.net/f', tab: { url: 'https://a.com/' } }), false);

// Grants
const now = 1_000_000;
let map = T.addGrants({}, 7, 0, ['c1', 'c2'], now, T.MENU_GRANT_TTL_MS);
assert.equal(T.findGrant(map, 7, 0, 'c1', now + 1), 'frame');
assert.equal(T.findGrant(map, 7, 2, 'c1', now + 1), null, 'other frame of the tab');
assert.equal(T.findGrant(map, 8, 0, 'c1', now + 1), null, 'other tab');
assert.equal(T.findGrant(map, 7, 0, 'c3', now + 1), null, 'not offered');
assert.equal(T.findGrant(map, 7, 0, 'c1', now + T.MENU_GRANT_TTL_MS + 1), null, 'expired');

map = T.addGrants(map, 7, T.ANY_FRAME, ['c9'], now, T.POPUP_GRANT_TTL_MS);
assert.equal(T.findGrant(map, 7, 5, 'c9', now + 1), 'tab', 'popup pick covers every frame');
assert.equal(T.findGrant(map, 7, 5, 'c9', now + T.POPUP_GRANT_TTL_MS + 1), null);

assert.deepEqual(T.pruneGrants(map, now + T.MENU_GRANT_TTL_MS + 1), {});
map = T.addGrants(map, 9, 0, ['x'], now, 1000);
const cleared = T.clearTabGrants(map, 7);
assert.equal(T.findGrant(cleared, 7, 0, 'c1', now + 1), null);
assert.equal(T.findGrant(cleared, 9, 0, 'x', now + 1), 'frame');
assert.deepEqual(T.addGrants({}, null, 0, ['c1'], now, 1000), {}, 'no tab, no grant');

// Cross-iframe payment card trust rules (Stripe/Braintree/Adyen vs ads)
assert.equal(T.isTrustedPaymentHost('js.stripe.com'), true);
assert.equal(T.isTrustedPaymentHost('assets.braintreegateway.com'), true);
assert.equal(T.isTrustedPaymentHost('checkoutshopper-live.adyen.com'), true);
assert.equal(T.isTrustedPaymentHost('checkout.pci.shopifyinc.com'), true);
assert.equal(T.isTrustedPaymentHost('evil-stripe.com'), false);
assert.equal(T.isTrustedPaymentHost('ads.example'), false);

const shopTop = 'https://shop.example/checkout';
const stripeFrame = 'https://js.stripe.com/v3/elements-inner-card-1.html';
assert.equal(T.isCardFrameTargetAllowed('https://js.stripe.com/v3/elements-inner-card-2.html', shopTop, stripeFrame), true, 'sibling Stripe frame allowed');
assert.equal(T.isCardFrameTargetAllowed('https://shop.example/pay', shopTop, stripeFrame), true, 'same-origin top frame allowed');
assert.equal(T.isCardFrameTargetAllowed('https://assets.braintreegateway.com/web/frame.html', shopTop, shopTop), true, 'HTTPS verified payment frame allowed');
assert.equal(T.isCardFrameTargetAllowed('http://js.stripe.com/insecure', shopTop, shopTop), false, 'HTTP payment frame rejected');
assert.equal(T.isCardFrameTargetAllowed('https://ads.example/tracker.html', shopTop, stripeFrame), false, 'third-party ad frame always blocked');

console.log('sender-trust tests passed');
