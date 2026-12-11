// Google rejects these requests before any reply is streamed, so retrying the HTTP
// request keeps the same conversation and never replays tools that already ran.
const GOOGLE = 'https://generativelanguage.googleapis.com';
export const BACKUP_SECRET = 'gemini-backup-keys';

export function parseGoogleKeys(raw) {
  return [...new Set(String(raw ?? '').split(/[\s,]+/).filter(Boolean))];
}

export function googleFailover(fetchImpl, getBackups, { now = Date.now } = {}) {
  const cooldowns = new Map();
  return async (input, init) => {
    const backups = getBackups();
    if (!backups.length || init?.method !== 'POST' || !String(input).startsWith(`${GOOGLE}/`)) {
      return fetchImpl(input, init);
    }
    const headers = new Headers(init.headers);
    const primary = headers.get('x-goog-api-key');
    const endpoint = new URL(String(input));
    if (!primary || !/^\/v1(?:beta|alpha)?\/(?:models\/[^/]+:(?:streamGenerateContent|generateContent)|interactions)$/.test(endpoint.pathname)) {
      return fetchImpl(input, init);
    }
    const keys = [...new Set([primary, ...backups])];
    let model = endpoint.pathname.match(/\/models\/([^/:]+)/)?.[1];
    if (!model) {
      try { model = JSON.parse(init.body).model; } catch { return fetchImpl(input, init); }
    }
    for (const [key, until] of cooldowns) if (until <= now()) cooldowns.delete(key);
    const bucket = (key) => `${model}:${key}`;
    const available = keys.filter((key) => !cooldowns.has(bucket(key)));
    // If everything is cooling down, make one attempt so the caller still gets Google's error.
    const ordered = available.length ? available : [keys.reduce((a, b) => cooldowns.get(bucket(a)) <= cooldowns.get(bucket(b)) ? a : b)];
    let response;
    for (const key of ordered) {
      init.signal?.throwIfAborted();
      await response?.body?.cancel().catch(() => {});
      headers.set('x-goog-api-key', key);
      response = await fetchImpl(input, { ...init, headers: new Headers(headers), redirect: 'error' });
      if (![400, 401, 402, 403, 429].includes(response.status)) return response;
      const body = await response.clone().text().catch(() => '');
      const rejectedKey = /API_KEY_(?:INVALID|EXPIRED|SERVICE_BLOCKED|HTTP_REFERRER_BLOCKED)|API key (?:not valid|expired|was reported as leaked)/i.test(body);
      const quota = response.status === 429 || response.status === 402 || /RESOURCE_EXHAUSTED|BILLING_DISABLED/i.test(body);
      if (!quota && !rejectedKey && response.status !== 401) return response;
      const retry = response.headers.get('retry-after');
      const delay = retry ? (Number.isFinite(Number(retry)) ? Number(retry) * 1000 : Date.parse(retry) - now()) : Number(body.match(/"retryDelay"\s*:\s*"(\d+(?:\.\d+)?)s"/)?.[1]) * 1000;
      cooldowns.set(bucket(key), now() + Math.max(1000, Number.isFinite(delay) ? delay : quota ? 300_000 : 600_000));
    }
    return response;
  };
}
