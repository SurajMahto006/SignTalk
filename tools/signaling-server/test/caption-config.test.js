const test = require('node:test');
const assert = require('node:assert/strict');
const { allowedCaptionOrigin, freeTierConfig, readConfig } = require('../caption-config');

test('require explicit free-tier confirmation from the same key source', () => {
  for (const flag of [undefined, '', 'false', 'TRUE', 'yes']) {
    const source = readConfig({ GEMINI_API_KEY: 'sample', GEMINI_FREE_TIER_CONFIRMED: flag });
    assert.deepEqual(freeTierConfig(source), {error: 'unconfirmed'});
  }
  assert.deepEqual(freeTierConfig({ GEMINI_API_KEY: '', GEMINI_FREE_TIER_CONFIRMED: 'true' }),
    {error: 'unconfigured'});
  assert.deepEqual(freeTierConfig({ GEMINI_API_KEY: 'a\nb', GEMINI_FREE_TIER_CONFIRMED: 'true' }),
    {error: 'invalid_key'});
  assert.deepEqual(freeTierConfig({ GEMINI_API_KEY: 'sample', GEMINI_FREE_TIER_CONFIRMED: 'true' }),
    {key: 'sample'});
});

test('caption requests must originate from local development or the same HTTPS host', () => {
  assert.ok(allowedCaptionOrigin('http://localhost:8080','127.0.0.1:8765'));
  assert.ok(allowedCaptionOrigin('https://demo.example','demo.example'));
  assert.ok(!allowedCaptionOrigin('http://demo.example','demo.example'));
  assert.ok(!allowedCaptionOrigin('https://unrelated.example','127.0.0.1:8765'));
  assert.ok(!allowedCaptionOrigin('https://unrelated.example','demo.example'));
  assert.ok(allowedCaptionOrigin('https://app.signtalk.web.app','signal.railway.app', { CAPTION_ALLOWED_ORIGINS: 'https://app.signtalk.web.app' }));
  assert.ok(!allowedCaptionOrigin(null,'127.0.0.1:8765'));
});
