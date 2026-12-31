const fs = require('node:fs');
const path = require('node:path');
const { parseEnv } = require('node:util');

// Keep each key paired with its own explicit approval. Never combine an
// unrelated environment key with the confirmation from a local file.
function readConfig(env = process.env) {
  if (env.GEMINI_API_KEY !== undefined || env.GEMINI_FREE_TIER_CONFIRMED !== undefined) {
    return env;
  }
  if (!env.LOCALAPPDATA) return {};
  try {
    return parseEnv(fs.readFileSync(path.join(env.LOCALAPPDATA, 'SignTalk', '.env'), 'utf8'));
  } catch {
    return {};
  }
}

function freeTierConfig(settings = readConfig()) {
  const key = settings.GEMINI_API_KEY?.trim();
  if (!key) return {error: 'unconfigured'};
  if (settings.GEMINI_FREE_TIER_CONFIRMED !== 'true') return {error: 'unconfirmed'};
  if (!/^[a-zA-Z0-9._~-]+$/.test(key)) return {error: 'invalid_key'};
  return {key};
}

// Restrict browser access to the local app, or the deployment's own HTTPS origin.
function allowedCaptionOrigin(origin, host, env = process.env) {
  if (!origin || !host) return false;
  try {
    const page = new URL(origin);
    const local = name => ['localhost', '127.0.0.1', '[::1]'].includes(name);
    if (local(page.hostname) && local(new URL('http://' + host).hostname)) {
      return ['http:', 'https:'].includes(page.protocol);
    }
    if (page.protocol === 'https:' && page.host === host) {
      return true;
    }
    const extra = (env.CAPTION_ALLOWED_ORIGINS || '')
      .split(',')
      .map(s => s.trim())
      .filter(Boolean);
    return page.protocol === 'https:' && extra.includes(page.origin);
  } catch {
    return false;
  }
}

module.exports = {freeTierConfig, allowedCaptionOrigin, readConfig};
