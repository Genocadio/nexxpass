// Shapes shared by the extension's pure modules, for `npm run typecheck`
// (tsconfig.json). Not shipped: the browser never loads this file.

/** The parts of an <input> the pure modules read: a real element or a test stub. */
interface FieldLike {
  getAttribute(name: string): string | null;
  disabled?: boolean;
  readOnly?: boolean;
  /** Text of the field's <label>, when the caller found one. */
  labelText?: string;
}

/** chrome.runtime.MessageSender, the fields the background trusts. */
interface MessageSenderLike {
  url?: string;
  origin?: string;
  frameId?: number;
  tab?: { id?: number; url?: string };
}

/** "tabId:frameId" (or "tabId:*") → credential id → expiry time (ms). */
type GrantMap = Record<string, Record<string, number>>;

/** Options the eligibility checks take. */
interface EligibilityOptions {
  inSearchContainer?: boolean;
  hasPasswordField?: boolean;
  loginContext?: boolean;
  isAccountCreationForm?: boolean;
}

/** Page context around one password field, for sign-up detection. */
interface SignupContext {
  passwordFields?: ReadonlyArray<FieldLike | null | undefined>;
  isAccountCreationForm?: boolean;
  hasTermsLink?: boolean;
  hasNameField?: boolean;
  url?: string;
}

/** A field's own rules for the password it takes. */
interface PasswordConstraints {
  minLength?: number;
  maxLength?: number;
  pattern?: string;
}

/** The user's choices for generated passwords (menu → Password options). */
interface GeneratorPrefs {
  mode?: 'random' | 'memorable';
  length?: number;
  words?: number;
  upper?: boolean;
  digits?: boolean;
  symbols?: boolean;
}

type ChosenRole = 'username' | 'password';

/** The stable attributes a field chosen by hand is remembered by. */
interface FieldFingerprint {
  type: string;
  id?: string;
  name?: string;
  autocomplete?: string;
  placeholder?: string;
  'aria-label'?: string;
}

/** chrome.storage.local[nexxpassFieldOverrides]: host → chosen fields. */
type FieldOverrides = Record<string, { username?: FieldFingerprint; password?: FieldFingerprint; updatedAt?: number }>;
