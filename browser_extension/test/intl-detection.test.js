// Username and login-form words beyond English.
const assert = require('node:assert/strict');
const E = require('../src/content/field-eligibility');

function input(attrs) {
  const all = { type: 'text', ...attrs };
  return { disabled: false, readOnly: false, getAttribute: (n) => (n in all ? String(all[n]) : null) };
}

for (const name of ['benutzername', 'nom_utilisateur', 'identifiant', 'usuario', 'nome_utente', 'gebruikersnaam', 'логин', 'ユーザー名', '用户名', '아이디', 'kullanıcı adı']) {
  assert.equal(E.isUsernameCandidate(input({ name })), true, `username field "${name}"`);
}
for (const name of ['courriel', 'correo', 'telefon', 'почта', 'メール']) {
  assert.equal(E.isUsernameCandidate(input({ name })), false, `"${name}" alone is not a username`);
  assert.equal(E.isUsernameCandidate(input({ name }), { hasPasswordField: true }), true, `"${name}" next to a password`);
}
for (const label of ['se connecter', 'anmelden', 'iniciar sesión', 'accedi', 'inloggen', 'войти', 'ログイン', '登录', '로그인']) {
  assert.ok(E.INTL_LOGIN_ACTION.test(label), `login button "${label}"`);
}
for (const label of ['créer un compte', 's inscrire', 'registrieren', 'crear cuenta', 'registrati', 'регистрация', '会員登録', '注册', '회원가입']) {
  assert.ok(E.INTL_SIGNUP_ACTION.test(label), `sign-up button "${label}"`);
}
// Whole words only in Latin scripts
assert.equal(E.INTL_USERNAME_HINT.test('utilisateurs liste'), false);
assert.equal(E.INTL_LOGIN_ACTION.test('entrarem'), false);
assert.equal(E.INTL_LOGIN_ACTION.test('se connecter maintenant'), true);

console.log('intl detection tests passed');
