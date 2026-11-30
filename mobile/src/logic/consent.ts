/**
 * Consent for debug recordings (GDPR): recordings are kept and sent only after the person agreed to
 * the current text. Bump CONSENT_VERSION whenever CONSENT_TEXT changes; the app then asks again.
 */

export const CONSENT_VERSION = 3;

export const CONTACT = "boing@ljungqvist.info";
export const PRIVACY_URL = "https://ljungqvist.info/boing/privacy/";

export const CONSENT_TITLE = "Send recordings to the developer?";

/** The consent text, paragraph by paragraph. */
export function consentText(phoneId: string): string[] {
  return [
    "When this is on, Boing records each measured jump, with pose and motion data (body positions, " +
      "accelerometer, gyroscope), and sends it to the developer automatically right after the jump, in the " +
      "background, also over mobile data. A jump's video is typically 50-100 MB. A jump that can't be sent " +
      "stays on the phone and is sent later. Agreeing also allows any recordings already waiting on " +
      "this phone to be sent under these terms.",
    `Who: Petter Ljungqvist, Finland (${CONTACT}). Why: to test and improve the height measurement. ` +
      "The developer's copies are stored in Finland, are not published, and are kept at most 2 years. " +
      "Deleted data also disappears from backups as they're replaced.",
    "The developer may send videos, extracted frames and related pose, motion or measurement data to " +
      "Anthropic's Claude services, including Claude Code, to help review jumps and improve Boing. " +
      "Anthropic and its service providers may process this material outside Finland and the European " +
      "Economic Area, including in the United States.",
    "Anthropic's retention and model training rules depend on the account terms and settings used. " +
      "The developer's 2-year limit does not cover cloud copies. On personal Claude accounts, enabling " +
      "model improvement can allow de-identified material to be kept for up to 5 years for model training. " +
      "The privacy policy explains these differences and deletion limits.",
    "Only record people who agree, and children only with a parent's permission.",
    `You can withdraw at any time in this menu and request deletion, or write to ${CONTACT}. ` +
      "The developer will delete their contribution copies and take available steps to remove cloud " +
      "review material. Provider exceptions apply, and deletion cannot undo model training already completed. " +
      `Your recording ID: ${phoneId}.`,
    `Privacy policy: ${PRIVACY_URL}`,
    "Saying no changes nothing else in the app.",
  ];
}

/** The first-start popup: the pitch (the consent text itself follows it, see consentText). */
export const WELCOME_TITLE = "Help make Boing better";

export const WELCOME_INTRO: string[] = [
  "Boing is a free, open-source project made by one person. The more real jumps it can learn from, " +
    "on different phones, lighting and jumping styles, the more accurate it gets for everyone.",
  "If you agree, each measured jump is sent in the background as a short video with pose and motion " +
    "data. The developer may review it with help from Anthropic's Claude services, as explained below. " +
    "You'd be directly helping to test and improve the height measurement. Thank you!",
  "It's completely optional, and Boing works exactly the same if you say no. You can change your mind at " +
    "any time in Settings → Debug recordings, and request deletion of your contributions.",
];

export const ABOUT_URL = "https://github.com/ljungqvist/boing";

export type Consent = { version: number; at: string };

/** Keep withdrawal and the recording ID accessible even when old consent needs renewing. */
export function hasRecordedConsent(settings: Record<string, unknown>): boolean {
  const c = settings.consent as Partial<Consent> | undefined;
  return typeof c === "object" && c !== null && typeof c.version === "number" && Number.isInteger(c.version) && c.version > 0;
}

/** A random recording ID for this phone: 12 lowercase hex characters. */
export function newPhoneId(rand: () => number = Math.random): string {
  let s = "";
  for (let i = 0; i < 12; i++) s += Math.floor(rand() * 16).toString(16);
  return s;
}

export function isPhoneId(x: unknown): x is string {
  return typeof x === "string" && /^[0-9a-f]{12}$/.test(x);
}

/** The person agreed to the current consent text. */
export function hasConsent(settings: Record<string, unknown>): boolean {
  const c = settings.consent as Partial<Consent> | undefined;
  return typeof c === "object" && c !== null && c.version === CONSENT_VERSION;
}

/**
 * Show the first-start popup: no valid consent, and not yet asked for this version of the text.
 * A person who said "Not now" (or withdrew) isn't asked again until CONSENT_VERSION changes.
 */
export function shouldAskConsent(settings: Record<string, unknown>): boolean {
  return !hasConsent(settings) && settings.consentAsked !== CONSENT_VERSION;
}

/** Recordings are kept: switched on and agreed to the current text. */
export function keepActive(settings: Record<string, unknown>): boolean {
  return settings.keep === true && hasConsent(settings);
}

/**
 * The server recordings go to: `fallback` (the real one) unless settings.json has `uploadServer` set to a
 * plain-HTTP loopback address. Only tests write it (scripts/test-upload-on-simulator.sh, with a local stub
 * server); the app never does, and nothing else is taken, so it can't send anyone's recordings elsewhere.
 * It is a setting rather than a launch argument because iOS starts the app again in the background, without
 * its launch arguments, when an upload ends: a test would then go on against the real server.
 */
export function uploadServerOf(settings: Record<string, unknown>, fallback: string): string {
  const s = settings.uploadServer;
  return typeof s === "string" && /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?(\/[^?#]*)?$/.test(s) ? s : fallback;
}

/** The session's folder on the server: start time first (sorts by time), then the phone. */
export function uploadFolder(sessionId: string, phoneId: string): string {
  return `${sessionId}_${phoneId}`;
}
