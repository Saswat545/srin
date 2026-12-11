import assert from 'node:assert/strict';
import { stream } from '@kenkaiiii/gg-ai';
import { googleFailover, parseGoogleKeys } from '../googlekeys.mjs';
import { explain } from '../errors.mjs';

const primary = 'first', backup = 'next';
const google = 'https://generativelanguage.googleapis.com/v1beta';
const textUrl = `${google}/models/gemini-3.8-flash:streamGenerateContent?alt=sse`;
const quota = () => new Response('{"error":{"status":"RESOURCE_EXHAUSTED"}}', { status: 429, headers: { 'retry-after': '2' } });
const wrongKey = () => new Response('{"error":{"details":[{"reason":"API_KEY_INVALID"}]}}', { status: 400 });
const ok = () => new Response('data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Hello"}]},"finishReason":"STOP"}]}\n\n');
const options = { method: 'POST', headers: { 'x-goog-api-key': primary }, body: '{"contents":[]}' };
assert.deepEqual(parseGoogleKeys('one, two\nthree,one'), ['one', 'two', 'three']);

{
  const calls = [];
  let now = 0;
  const request = googleFailover(async (url, opts) => {
    const key = new Headers(opts.headers).get('x-goog-api-key');
    calls.push([url, key, opts.body]);
    return key === primary && now === 0 ? quota() : ok();
  }, () => [primary, backup], { now: () => now });
  assert.equal((await request(textUrl, options)).status, 200);
  assert.equal((await request(textUrl, options)).status, 200);
  now = 3000;
  assert.equal((await request(textUrl, options)).status, 200);
  assert.deepEqual(calls.map(([, key]) => key), [primary, backup, backup, primary]);
  assert.ok(calls.every(([url, , body]) => url === textUrl && body === options.body), 'the same model and input are retried');
  assert.equal(options.headers['x-goog-api-key'], primary);
}

{
  const calls = [];
  const request = googleFailover(async (_, opts) => {
    const key = new Headers(opts.headers).get('x-goog-api-key');
    calls.push(key);
    return wrongKey();
  }, () => [backup]);
  const denied = await request(`${google}/interactions`, { ...options, body: '{"model":"gemini-3.8-flash-tts"}' });
  assert.deepEqual(calls, [primary, backup]);
  assert.equal(denied.status, 400);
  assert.match(await denied.text(), /API_KEY_INVALID/);
  calls.length = 0;
  await request('https://generativelanguage.googleapis.com.example/models/gemini:generateContent', options);
  assert.deepEqual(calls, [primary], 'the backup key stays on the Google host');
  calls.length = 0;
  const stopped = AbortSignal.abort();
  await assert.rejects(request(textUrl, { ...options, signal: stopped }), { name: 'AbortError' });
  assert.deepEqual(calls, []);
}

{
  const calls = [];
  const request = googleFailover(async (_, opts) => {
    const key = new Headers(opts.headers).get('x-goog-api-key');
    calls.push(key);
    return new Response('{"error":{"status":"INVALID_ARGUMENT"}}', { status: 400 });
  }, () => [backup]);
  assert.equal((await request(textUrl, options)).status, 400);
  assert.deepEqual(calls, [primary], 'an invalid request has the same problem with another key');
}

// The same transport used by Classic receives the backup's reply in the original request.
{
  const original = globalThis.fetch;
  const calls = [];
  globalThis.fetch = googleFailover(async (_, opts) => {
    const key = new Headers(opts.headers).get('x-goog-api-key');
    calls.push(key);
    return key === primary ? quota() : ok();
  }, () => [backup]);
  try {
    const result = stream({ provider: 'gemini', model: 'gemini-3.8-flash', apiKey: primary, messages: [{ role: 'user', content: 'Hi' }] });
    result.response.catch(() => {});
    const events = [];
    for await (const event of result) events.push(event);
    assert.ok(events.some((e) => e.type === 'text_delta' && e.text === 'Hello'));
    assert.deepEqual(calls, [primary, backup]);
  } finally { globalThis.fetch = original; }
}

assert.equal(explain('reply', 'Gemini API error (429): RESOURCE_EXHAUSTED').code, 'E2D');
assert.equal(explain('reply', 'Google rejected the Gemini API key: it is not valid.').code, 'E2C');
assert.equal(explain('reply', 'Gemini API error (404): NOT_FOUND').code, 'E26');
assert.equal(explain('reply', 'Gemini API error (400): INVALID_ARGUMENT').code, 'E2B');
console.log('Google key failover tests: passed');
