/**
 * Structured diagnostic logger for SignTalk browser modules.
 * Format: `[SignTalk][<Category>][<LEVEL>] <message>`
 *
 * Control verbosity:
 *   globalThis.SignTalkDebug = true;
 *   or localStorage.setItem('st_debug_logs', 'true');
 *
 * Never logs Firebase ID tokens, passwords, API keys, or credentials.
 */

const SENSITIVE_KEY_RE = /^(token|idtoken|password|secret|credential|apikey|api_key|authorization|authtoken)$/i;

function isDebugEnabled() {
  try {
    if (globalThis.SignTalkDebug === true) return true;
    if (globalThis.SignTalkDebug === false) return false;
    return globalThis.localStorage?.getItem('st_debug_logs') === 'true';
  } catch (_) {
    return false;
  }
}

function sanitizeMeta(meta) {
  if (!meta || typeof meta !== 'object') return undefined;
  const out = {};
  for (const [k, v] of Object.entries(meta)) {
    if (SENSITIVE_KEY_RE.test(k)) {
      out[k] = '[REDACTED]';
    } else if (v instanceof Error) {
      out[k] = `${v.name}: ${v.message}`;
    } else if (v && typeof v === 'object' && !Array.isArray(v)) {
      out[k] = sanitizeMeta(v);
    } else {
      out[k] = v;
    }
  }
  return out;
}

function emit(category, level, message, meta) {
  if (level === 'DEBUG' && !isDebugEnabled()) return;
  const prefix = `[SignTalk][${category}][${level}] ${message}`;
  const cleanMeta = sanitizeMeta(meta);
  const fn =
    level === 'ERROR'
      ? console.error
      : level === 'WARN'
        ? console.warn
        : level === 'DEBUG'
          ? console.debug
          : console.info;
  if (cleanMeta !== undefined) fn(prefix, cleanMeta);
  else fn(prefix);
}

export const logger = {
  debug: (category, message, meta) => emit(category, 'DEBUG', message, meta),
  info: (category, message, meta) => emit(category, 'INFO', message, meta),
  warn: (category, message, meta) => emit(category, 'WARN', message, meta),
  error: (category, message, meta) => emit(category, 'ERROR', message, meta),
  setDebug: (enabled) => {
    globalThis.SignTalkDebug = Boolean(enabled);
    try {
      globalThis.localStorage?.setItem('st_debug_logs', enabled ? 'true' : 'false');
    } catch (_) {}
  },
  isDebugEnabled,
};

globalThis.SignTalkLogger = logger;
