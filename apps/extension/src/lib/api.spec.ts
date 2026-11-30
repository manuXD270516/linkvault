import { afterEach, describe, expect, it, vi, type MockInstance } from 'vitest';
import { CSRF_HEADER_NAME, CSRF_HEADER_VALUE } from './csrf';
import {
  API_OPERATION_TIMEOUT_MS,
  REFRESH_ATTEMPT_TIMEOUT_MS,
  REFRESH_FLIGHT_TIMEOUT_MS,
  ApiHttpError,
  ApiTransportError,
  ExtensionApi,
  sessionFromAuthResponse,
} from './api';
import type { RefreshRetryPolicy } from './refresh';
import { readSession, writeSession } from './storage';
import { SessionReplacedError } from './transport-error';
import type { ExtensionSession } from './storage';

const user = {
  id: 'u1',
  email: 'ana@example.com',
  displayName: 'Ana',
};

describe('sessionFromAuthResponse', () => {
  it('calcula accessExpiresAt desde expiresIn', () => {
    const session = sessionFromAuthResponse(
      {
        accessToken: 'a1',
        refreshToken: 'r1',
        expiresIn: 900,
        user,
      },
      1_000_000,
    );
    expect(session).toEqual({
      accessToken: 'a1',
      refreshToken: 'r1',
      accessExpiresAt: 1_000_000 + 900_000,
      user,
    });
  });
});

describe('ExtensionApi auth headers', () => {
  it('envía X-Requested-With: linkvault en login de extensión', async () => {
    const calls: Array<{ url: string; init: RequestInit | undefined }> = [];
    const fetchMock: typeof fetch = async (input, init) => {
      calls.push({ url: String(input), init });
      return jsonResponse({
        accessToken: 'a1',
        refreshToken: 'r1',
        expiresIn: 900,
        user,
      });
    };
    const api = new ExtensionApi({ fetch: fetchMock });
    stubStorage();

    await api.login('ana@example.com', 'secret');

    expect(calls).toHaveLength(1);
    const first = calls[0];
    expect(first).toBeDefined();
    expect(first?.url).toContain('/api/auth/extension/login');
    const headers = new Headers(first?.init?.headers);
    expect(headers.get(CSRF_HEADER_NAME)).toBe(CSRF_HEADER_VALUE);
  });

  it('arma POST /api/links sin groupId por defecto', async () => {
    const calls: Array<{ url: string; init: RequestInit | undefined }> = [];
    const fetchMock: typeof fetch = async (input, init) => {
      const url = String(input);
      calls.push({ url, init });
      if (url.includes('/api/links')) {
        return jsonResponse({
          link: { id: 'l1' },
          created: true,
          shared: 'created',
          alreadyInGroups: [],
        });
      }
      throw new Error(`unexpected ${url}`);
    };
    const api = new ExtensionApi({ fetch: fetchMock });
    stubStorage({
      accessToken: 'a1',
      refreshToken: 'r1',
      accessExpiresAt: Date.now() + 60_000,
      user,
    });

    await api.saveLink('https://www.linkedin.com/jobs/view/123');

    expect(calls).toHaveLength(1);
    const first = calls[0];
    expect(first).toBeDefined();
    expect(JSON.parse(String(first?.init?.body))).toEqual({
      url: 'https://www.linkedin.com/jobs/view/123',
    });
    const headers = new Headers(first?.init?.headers);
    expect(headers.get('Authorization')).toBe('Bearer a1');
  });

  it('sin sesión no llama a POST /api/links', async () => {
    const calls: string[] = [];
    const fetchMock: typeof fetch = async (input) => {
      calls.push(String(input));
      throw new Error(`unexpected ${String(input)}`);
    };
    const api = new ExtensionApi({ fetch: fetchMock });
    stubStorage(null);

    await expect(
      api.saveLink('https://www.linkedin.com/jobs/view/123'),
    ).rejects.toMatchObject({ status: 401, code: 'unauthorized' });
    expect(calls).toEqual([]);
  });
});

describe('ApiHttpError', () => {
  it('expone status y code', () => {
    const error = new ApiHttpError(409, 'refresh_conflict');
    expect(error.status).toBe(409);
    expect(error.code).toBe('refresh_conflict');
  });
});

/** Fetch falso que respeta `init.signal`: rechaza con AbortError al abortarse. */
function abortableFetch(
  respond: (url: string, init: RequestInit | undefined) => Promise<Response> | null,
  calls: Array<{ url: string; init: RequestInit | undefined }> = [],
): typeof fetch {
  return (input, init) => {
    const url = String(input);
    calls.push({ url, init });
    const signal = init?.signal ?? undefined;
    return new Promise<Response>((resolve, reject) => {
      const onAbort = (): void => reject(new DOMException('Aborted', 'AbortError'));
      if (signal?.aborted === true) {
        onAbort();
        return;
      }
      signal?.addEventListener('abort', onAbort, { once: true });
      const result = respond(url, init);
      if (result !== null) {
        const release = (): void => signal?.removeEventListener('abort', onAbort);
        result.then(
          (value) => {
            release();
            resolve(value);
          },
          (error: unknown) => {
            release();
            reject(error);
          },
        );
      }
    });
  };
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function stubStorage(session: ExtensionSession | null = null): void {
  const store = new Map<string, unknown>();
  if (session !== null) {
    store.set('lv_ext_access_token', session.accessToken);
    store.set('lv_ext_refresh_token', session.refreshToken);
    store.set('lv_ext_access_expires_at', session.accessExpiresAt);
    store.set('lv_ext_user', session.user);
  }

  (globalThis as { chrome?: unknown }).chrome = {
    storage: {
      local: {
        async get(keys?: string | string[]) {
          const list = Array.isArray(keys) ? keys : keys === undefined ? [] : [keys];
          const out: Record<string, unknown> = {};
          for (const key of list) {
            if (store.has(key)) {
              out[key] = store.get(key);
            }
          }
          return out;
        },
        async set(items: Record<string, unknown>) {
          for (const [key, value] of Object.entries(items)) {
            store.set(key, value);
          }
        },
        async remove(keys: string | string[]) {
          for (const key of Array.isArray(keys) ? keys : [keys]) {
            store.delete(key);
          }
        },
        async clear() {
          store.clear();
        },
      },
    },
  };
}

const signedIn: ExtensionSession = {
  accessToken: 'a1',
  refreshToken: 'r1',
  accessExpiresAt: Date.now() + 60_000,
  user,
};

const savedBody = {
  link: { id: 'l1' },
  created: true,
  shared: 'created',
  alreadyInGroups: [],
};

describe('ExtensionApi operation deadline', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('exports the operation timeout of 15000 ms', () => {
    expect(API_OPERATION_TIMEOUT_MS).toBe(15_000);
  });

  it('saveLink aborts the fetch and fails with timeout at 15000 ms', async () => {
    vi.useFakeTimers();
    const calls: Array<{ url: string; init: RequestInit | undefined }> = [];
    const api = new ExtensionApi({ fetch: abortableFetch(() => null, calls) });
    stubStorage(signedIn);

    const result = api.saveLink('https://www.linkedin.com/jobs/view/123');
    const assertion = expect(result).rejects.toBeInstanceOf(ApiTransportError);
    const rejection = result.catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(14_999);
    expect(calls[0]?.init?.signal?.aborted).toBe(false);
    await vi.advanceTimersByTimeAsync(1);
    await assertion;
    expect(calls[0]?.init?.signal?.aborted).toBe(true);
    expect(await rejection).toMatchObject({ code: 'timeout' });
    expect(vi.getTimerCount()).toBe(0);
  });

  it('saveLink returns the response that arrives at 14999 ms and leaves no pending timers', async () => {
    vi.useFakeTimers();
    const calls: Array<{ url: string; init: RequestInit | undefined }> = [];
    const api = new ExtensionApi({
      fetch: abortableFetch(
        () =>
          new Promise<Response>((resolve) => {
            setTimeout(() => resolve(jsonResponse(savedBody, 201)), 14_999);
          }),
        calls,
      ),
    });
    stubStorage(signedIn);

    const result = api.saveLink('https://www.linkedin.com/jobs/view/123');
    await vi.advanceTimersByTimeAsync(15_000);
    await expect(result).resolves.toMatchObject({ created: true });
    expect(calls[0]?.init?.signal).toBeInstanceOf(AbortSignal);
    expect(calls[0]?.init?.signal?.aborted).toBe(false);
    expect(vi.getTimerCount()).toBe(0);
  });

  it('login fails with network_error and a fixed message when fetch rejects before the deadline', async () => {
    vi.useFakeTimers();
    const api = new ExtensionApi({
      fetch: () => Promise.reject(new TypeError('fetch failed for s3cret-sim at http://localhost:3000')),
    });
    stubStorage();

    const error = await api.login('ana@example.com', 's3cret-sim').catch((e: unknown) => e);

    expect(error).toBeInstanceOf(ApiTransportError);
    expect(error).toMatchObject({ code: 'network_error', message: 'Network error' });
    const failure = error as ApiTransportError;
    expect(JSON.stringify(failure)).not.toContain('s3cret-sim');
    expect(failure.message).not.toContain('s3cret-sim');
    expect(failure.message).not.toContain('localhost');
    expect(failure.cause).toBeUndefined();
    expect(vi.getTimerCount()).toBe(0);
  });

  it('a 429 and a 503 keep ApiHttpError with their status and code', async () => {
    const api429 = new ExtensionApi({
      fetch: async () => jsonResponse({ code: 'too_many_attempts' }, 429),
    });
    stubStorage();
    await expect(api429.login('ana@example.com', 'x')).rejects.toMatchObject({
      name: 'ApiHttpError',
      status: 429,
      code: 'too_many_attempts',
    });

    const api503 = new ExtensionApi({
      fetch: async () => jsonResponse({ code: 'internal_error' }, 503),
    });
    stubStorage();
    await expect(api503.login('ana@example.com', 'x')).rejects.toMatchObject({
      name: 'ApiHttpError',
      status: 503,
      code: 'internal_error',
    });
  });

  it('saveLink sends a single POST /api/links when the deadline expires', async () => {
    vi.useFakeTimers();
    const calls: Array<{ url: string; init: RequestInit | undefined }> = [];
    const api = new ExtensionApi({ fetch: abortableFetch(() => null, calls) });
    stubStorage(signedIn);

    const result = api.saveLink('https://www.linkedin.com/jobs/view/123');
    const assertion = expect(result).rejects.toMatchObject({ code: 'timeout' });
    await vi.advanceTimersByTimeAsync(40_000);
    await assertion;
    expect(calls.filter((call) => call.url.includes('/api/links'))).toHaveLength(1);
    expect(calls).toHaveLength(1);
  });

  it('logout clears the stored session when the request fails with network_error or timeout', async () => {
    vi.useFakeTimers();
    const networkApi = new ExtensionApi({
      fetch: () => Promise.reject(new TypeError('down')),
    });
    stubStorage(signedIn);
    await expect(networkApi.logout()).rejects.toMatchObject({ code: 'network_error' });
    expect(await readSession()).toBeNull();

    const hangApi = new ExtensionApi({ fetch: abortableFetch(() => null) });
    stubStorage(signedIn);
    const result = hangApi.logout();
    const assertion = expect(result).rejects.toMatchObject({ code: 'timeout' });
    await vi.advanceTimersByTimeAsync(15_000);
    await assertion;
    expect(await readSession()).toBeNull();
    expect(vi.getTimerCount()).toBe(0);
  });

  it('listGroups fails with timeout at 15000 ms', async () => {
    vi.useFakeTimers();
    const api = new ExtensionApi({ fetch: abortableFetch(() => null) });
    stubStorage(signedIn);

    const result = api.listGroups();
    const assertion = expect(result).rejects.toMatchObject({ code: 'timeout' });
    await vi.advanceTimersByTimeAsync(15_000);
    await assertion;
  });
});

type Call = { url: string; init: RequestInit | undefined; at: number };

const isRefreshUrl = (url: string): boolean => url.includes('/api/auth/extension/refresh');
const isLoginUrl = (url: string): boolean => url.includes('/api/auth/extension/login');

function after(ms: number, make: () => Response): Promise<Response> {
  return new Promise<Response>((resolve) => {
    setTimeout(() => resolve(make()), ms);
  });
}

function rotated(refreshToken: string): Response {
  return jsonResponse({ accessToken: 'a2', refreshToken, expiresIn: 900, user });
}

function conflict(): Promise<Response> {
  return Promise.resolve(jsonResponse({ code: 'refresh_conflict' }, 409));
}

const fixedPolicy = (delaysMs: readonly number[]): RefreshRetryPolicy => ({
  delaysMs,
  jitterRatio: 0,
  random: () => 0.5,
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
});

/** Fetch falso con reloj: `handler` recibe la URL y el número de llamada de esa URL. */
function scriptedFetch(handler: (url: string, nth: number) => Promise<Response> | null): {
  fetchFn: typeof fetch;
  calls: Call[];
} {
  const calls: Call[] = [];
  const counts = new Map<string, number>();
  const inner = abortableFetch((url) => {
    const key = isRefreshUrl(url) ? 'refresh' : url;
    const nth = (counts.get(key) ?? 0) + 1;
    counts.set(key, nth);
    return handler(url, nth);
  });
  // Se anota toda llamada a `fetch`, aunque llegue con la señal ya abortada.
  const fetchFn: typeof fetch = (input, init) => {
    calls.push({ url: String(input), init, at: Date.now() });
    return inner(input, init);
  };
  return { fetchFn, calls };
}

describe('ExtensionApi refresh deadlines', () => {
  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it('exports the refresh timeouts', () => {
    expect(REFRESH_ATTEMPT_TIMEOUT_MS).toBe(5000);
    expect(REFRESH_FLIGHT_TIMEOUT_MS).toBe(25_000);
  });

  it('a refresh attempt that never answers is aborted at 5000 ms and retried at once', async () => {
    vi.useFakeTimers();
    const start = Date.now();
    const { fetchFn, calls } = scriptedFetch((_url, nth) =>
      nth === 1 ? null : Promise.resolve(rotated('r2')),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const result = api.refresh();
    await vi.advanceTimersByTimeAsync(4999);
    expect(calls).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(1);
    await expect(result).resolves.toMatchObject({ refreshToken: 'r2' });

    expect(calls).toHaveLength(2);
    expect(calls[0]?.init?.signal?.aborted).toBe(true);
    expect(calls[0]?.at).toBe(start);
    expect(calls[1]?.at).toBe(start + 5000);
  });

  it('a refresh whose first attempt times out after the server rotated stores the token of the immediate retry', async () => {
    vi.useFakeTimers();
    const sentTokens: string[] = [];
    const { fetchFn } = scriptedFetch((_url, nth) =>
      nth === 1 ? null : Promise.resolve(rotated('r-sibling')),
    );
    const recording: typeof fetch = (input, init) => {
      sentTokens.push((JSON.parse(String(init?.body)) as { refreshToken: string }).refreshToken);
      return fetchFn(input, init);
    };
    const api = new ExtensionApi({ fetch: recording });
    stubStorage(signedIn);

    const result = api.refresh();
    await vi.advanceTimersByTimeAsync(5000);
    await result;

    expect(sentTokens).toEqual(['r1', 'r1']);
    expect((await readSession())?.refreshToken).toBe('r-sibling');
  });

  it('two refresh timeouts keep the stored session and release the mutex', async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch(() => null);
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const first = api.refresh();
    const firstAssertion = expect(first).rejects.toMatchObject({ code: 'timeout' });
    await vi.advanceTimersByTimeAsync(10_000);
    await firstAssertion;
    expect(calls).toHaveLength(2);
    expect((await readSession())?.refreshToken).toBe('r1');
    expect(vi.getTimerCount()).toBe(0);

    const second = api.refresh();
    const secondAssertion = expect(second).rejects.toMatchObject({ code: 'timeout' });
    await vi.advanceTimersByTimeAsync(0);
    expect(calls).toHaveLength(3);
    await vi.advanceTimersByTimeAsync(10_000);
    await secondAssertion;
  });

  it('the flight cap during an attempt or a 409 sleep sends no more fetches until 40000 ms and writes nothing', async () => {
    vi.useFakeTimers();

    // Tope durante el sleep de un 409: 409 a los 0, 10000 y 20000; el tope llega a los 25000.
    const sleeping = scriptedFetch(() => conflict());
    const apiSleeping = new ExtensionApi({
      fetch: sleeping.fetchFn,
      retryPolicy: fixedPolicy([10_000, 10_000, 10_000]),
    });
    stubStorage(signedIn);
    const sleepingAssertion = expect(apiSleeping.refresh()).rejects.toMatchObject({
      code: 'timeout',
    });
    await vi.advanceTimersByTimeAsync(40_000);
    await sleepingAssertion;
    expect(sleeping.calls).toHaveLength(3);
    expect((await readSession())?.refreshToken).toBe('r1');
    expect(vi.getTimerCount()).toBe(0);

    // Tope durante un intento: 409 a los 0, sleep de 22000 y el intento colgado cuando llega el tope.
    const attempt = scriptedFetch((_url, nth) => (nth === 1 ? conflict() : null));
    const apiAttempt = new ExtensionApi({
      fetch: attempt.fetchFn,
      retryPolicy: fixedPolicy([22_000]),
    });
    stubStorage(signedIn);
    const attemptAssertion = expect(apiAttempt.refresh()).rejects.toMatchObject({
      code: 'timeout',
    });
    await vi.advanceTimersByTimeAsync(40_000);
    await attemptAssertion;
    expect(attempt.calls).toHaveLength(2);
    expect((await readSession())?.refreshToken).toBe('r1');
    expect(vi.getTimerCount()).toBe(0);
  });

  it('a save whose refresh hangs fails with timeout at 15000 ms', async () => {
    vi.useFakeTimers();
    const start = Date.now();
    const { fetchFn, calls } = scriptedFetch((url) =>
      isRefreshUrl(url) ? null : after(7000, () => jsonResponse({ code: 'unauthorized' }, 401)),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    let settledAt = -1;
    const result = api.saveLink('https://www.linkedin.com/jobs/view/123').catch((error: unknown) => {
      settledAt = Date.now();
      return error;
    });
    await vi.advanceTimersByTimeAsync(17_000);
    expect(await result).toMatchObject({ code: 'timeout' });
    expect(settledAt - start).toBe(15_000);
    expect(calls.filter((call) => isRefreshUrl(call.url))).toHaveLength(2);
    expect(calls.filter((call) => !isRefreshUrl(call.url))).toHaveLength(1);
  });

  it('the caller deadline does not abort the shared refresh fetch', async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch((url, nth) => {
      if (!isRefreshUrl(url)) {
        return after(7000, () => jsonResponse({ code: 'unauthorized' }, 401));
      }
      return nth === 1 ? null : after(4000, () => rotated('r2'));
    });
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const result = api
      .saveLink('https://www.linkedin.com/jobs/view/123')
      .catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(15_000);
    expect(await result).toMatchObject({ code: 'timeout' });
    const retry = calls.filter((call) => isRefreshUrl(call.url))[1];
    expect(retry?.init?.signal?.aborted).toBe(false);
    await vi.advanceTimersByTimeAsync(2000);
  });

  it('a refresh response that arrives after the caller timed out is written to storage', async () => {
    vi.useFakeTimers();
    const { fetchFn } = scriptedFetch((url, nth) => {
      if (!isRefreshUrl(url)) {
        return after(7000, () => jsonResponse({ code: 'unauthorized' }, 401));
      }
      return nth === 1 ? null : after(4000, () => rotated('r-late'));
    });
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const result = api
      .saveLink('https://www.linkedin.com/jobs/view/123')
      .catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(15_000);
    expect(await result).toMatchObject({ code: 'timeout' });
    expect((await readSession())?.refreshToken).toBe('r1');
    await vi.advanceTimersByTimeAsync(1000);
    expect((await readSession())?.refreshToken).toBe('r-late');
    expect(vi.getTimerCount()).toBe(0);
  });

  it('public refresh waiting on an already open flight fails with timeout at its own deadline', async () => {
    vi.useFakeTimers();
    const start = Date.now();
    const { fetchFn } = scriptedFetch(() => conflict());
    const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([22_000]) });
    stubStorage(signedIn);

    const opener = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(6000);
    let settledAt = -1;
    const waiter = api.refresh().catch((error: unknown) => {
      settledAt = Date.now();
      return error;
    });
    await vi.advanceTimersByTimeAsync(20_000);
    expect(await waiter).toMatchObject({ code: 'timeout' });
    expect(settledAt - start).toBe(6000 + 15_000);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(await opener).toMatchObject({ code: 'timeout' });
  });

  it('no unhandled rejection when the refresh fails after its caller left', async () => {
    const unhandled: unknown[] = [];
    const onUnhandled = (reason: unknown): void => {
      unhandled.push(reason);
    };
    process.on('unhandledRejection', onUnhandled);
    try {
      vi.useFakeTimers();
      const { fetchFn } = scriptedFetch(() => conflict());
      const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([20_000]) });
      stubStorage(signedIn);

      const result = api.refresh().catch((error: unknown) => error);
      await vi.advanceTimersByTimeAsync(15_000);
      expect(await result).toMatchObject({ code: 'timeout' });
      await vi.advanceTimersByTimeAsync(15_000);
      vi.useRealTimers();
      await new Promise((resolve) => setImmediate(resolve));
      expect(unhandled).toEqual([]);
    } finally {
      process.off('unhandledRejection', onUnhandled);
    }
  });

  it('the attempt deadline forwards the flight abort without AbortSignal.any', async () => {
    vi.useFakeTimers();
    const holder = AbortSignal as unknown as { any?: unknown };
    const original = holder.any;
    delete holder.any;
    const recorded: Array<{ add: MockInstance; remove: MockInstance }> = [];
    class RecordingController extends AbortController {
      constructor() {
        super();
        recorded.push({
          add: vi.spyOn(this.signal, 'addEventListener'),
          remove: vi.spyOn(this.signal, 'removeEventListener'),
        });
      }
    }
    vi.stubGlobal('AbortController', RecordingController);
    try {
      // El tope del vuelo aborta el `fetch` del intento en curso.
      const hanging = scriptedFetch((_url, nth) => (nth === 1 ? conflict() : null));
      const apiHanging = new ExtensionApi({
        fetch: hanging.fetchFn,
        retryPolicy: fixedPolicy([24_000]),
      });
      stubStorage(signedIn);
      const capped = apiHanging.refresh().catch((error: unknown) => error);
      await vi.advanceTimersByTimeAsync(24_500);
      const attemptSignal = hanging.calls[1]?.init?.signal;
      expect(attemptSignal).toBeDefined();
      expect(attemptSignal?.aborted).toBe(false);
      await vi.advanceTimersByTimeAsync(1000);
      expect(attemptSignal?.aborted).toBe(true);
      expect(await capped).toMatchObject({ code: 'timeout' });
      recorded.length = 0;

      // Un vuelo sin abortos no deja listeners de `abort` en ninguna señal.
      const quick = scriptedFetch(() => Promise.resolve(rotated('r2')));
      const apiQuick = new ExtensionApi({ fetch: quick.fetchFn });
      stubStorage(signedIn);
      await apiQuick.refresh();
      const count = (pick: 'add' | 'remove'): number =>
        recorded.reduce(
          (sum, entry) =>
            sum + entry[pick].mock.calls.filter((args) => args[0] === 'abort').length,
          0,
        );
      expect(count('add')).toBeGreaterThan(0);
      expect(count('remove')).toBe(count('add'));
    } finally {
      holder.any = original;
    }
  });

  it('a flight aborted by the cap rejects by its reason before isConflict or isTimeout', async () => {
    vi.useFakeTimers();
    // El abort del tope durante un intento no se reintenta como `timeout`: un solo fetch tras el 409.
    const { fetchFn, calls } = scriptedFetch((_url, nth) => (nth === 1 ? conflict() : null));
    const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([24_000]) });
    stubStorage(signedIn);
    const result = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(30_000);
    expect(await result).toMatchObject({ code: 'timeout' });
    expect(calls).toHaveLength(2);
  });
});

interface Gate {
  promise: Promise<Response>;
  resolve: (response: Response) => void;
}

function gate(): Gate {
  let resolve!: (response: Response) => void;
  const promise = new Promise<Response>((res) => {
    resolve = res;
  });
  return { promise, resolve };
}


function accountB(): Response {
  return jsonResponse({ accessToken: 'aB', refreshToken: 'rB', expiresIn: 900, user });
}

function sentRefreshToken(call: Call | undefined): string {
  return (JSON.parse(String(call?.init?.body)) as { refreshToken: string }).refreshToken;
}

describe('ExtensionApi refresh rejections and session epoch', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('a 401 invalid_refresh from the refresh clears the stored session', async () => {
    const { fetchFn } = scriptedFetch((url) =>
      isRefreshUrl(url)
        ? Promise.resolve(jsonResponse({ code: 'invalid_refresh' }, 401))
        : Promise.resolve(jsonResponse({ code: 'unauthorized' }, 401)),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    await expect(
      api.saveLink('https://www.linkedin.com/jobs/view/123'),
    ).rejects.toMatchObject({ status: 401, code: 'invalid_refresh' });
    expect(await readSession()).toBeNull();
  });

  it('a refresh response that arrives after logout is not written', async () => {
    vi.useFakeTimers();
    const pending = gate();
    const { fetchFn } = scriptedFetch((url) => {
      if (isRefreshUrl(url)) {
        return pending.promise;
      }
      return Promise.resolve(new Response(null, { status: 204 }));
    });
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.logout();
    pending.resolve(rotated('r2'));
    await vi.advanceTimersByTimeAsync(10);

    expect(await refreshed).toMatchObject({ code: 'session_replaced' });
    expect(await readSession()).toBeNull();
  });

  it('a refresh response of account A that arrives after login of account B is not written', async () => {
    vi.useFakeTimers();
    const pending = gate();
    const { fetchFn } = scriptedFetch((url) =>
      isRefreshUrl(url) ? pending.promise : Promise.resolve(accountB()),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.login('b@example.com', 'x');
    pending.resolve(rotated('rA-rotated'));
    await vi.advanceTimersByTimeAsync(10);

    expect(await refreshed).toMatchObject({ code: 'session_replaced' });
    expect((await readSession())?.refreshToken).toBe('rB');
  });

  it('a refresh requested after a login does not reuse the flight of the previous epoch', async () => {
    vi.useFakeTimers();
    const first = gate();
    const second = gate();
    const { fetchFn, calls } = scriptedFetch((url, nth) => {
      if (isRefreshUrl(url)) {
        return nth === 1 ? first.promise : second.promise;
      }
      return Promise.resolve(accountB());
    });
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const flightA = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.login('b@example.com', 'x');
    const flightB = api.refresh();
    await vi.advanceTimersByTimeAsync(10);

    const refreshCalls = calls.filter((call) => isRefreshUrl(call.url));
    expect(refreshCalls).toHaveLength(2);
    expect(sentRefreshToken(refreshCalls[1])).toBe('rB');

    second.resolve(rotated('rB2'));
    await expect(flightB).resolves.toMatchObject({ refreshToken: 'rB2' });
    first.resolve(rotated('rA2'));
    await flightA;
  });

  it('a 401 from the refresh does not clear a session replaced by a login in the meantime', async () => {
    vi.useFakeTimers();
    const pending = gate();
    const { fetchFn } = scriptedFetch((url) =>
      isRefreshUrl(url) ? pending.promise : Promise.resolve(accountB()),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.login('b@example.com', 'x');
    pending.resolve(jsonResponse({ code: 'invalid_refresh' }, 401));
    await vi.advanceTimersByTimeAsync(10);

    expect(await refreshed).toMatchObject({ code: 'session_replaced' });
    expect((await readSession())?.refreshToken).toBe('rB');
  });

  it('a failed login neither bumps the epoch nor discards the flight', async () => {
    vi.useFakeTimers();
    const pending = gate();
    const { fetchFn, calls } = scriptedFetch((url) =>
      isRefreshUrl(url)
        ? pending.promise
        : Promise.resolve(jsonResponse({ code: 'invalid_credentials' }, 401)),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh();
    await vi.advanceTimersByTimeAsync(10);
    await expect(api.login('ana@example.com', 'wrong')).rejects.toMatchObject({ status: 401 });
    const joined = api.refresh();
    pending.resolve(rotated('r2'));
    await vi.advanceTimersByTimeAsync(10);

    await expect(refreshed).resolves.toMatchObject({ refreshToken: 'r2' });
    await expect(joined).resolves.toMatchObject({ refreshToken: 'r2' });
    expect(calls.filter((call) => isRefreshUrl(call.url))).toHaveLength(1);
    expect((await readSession())?.refreshToken).toBe('r2');
  });

  it('a flight discarded by epoch rejects with session_replaced', async () => {
    vi.useFakeTimers();
    const pending = gate();
    const { fetchFn } = scriptedFetch((url) =>
      isRefreshUrl(url) ? pending.promise : Promise.resolve(new Response(null, { status: 204 })),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.logout();
    pending.resolve(rotated('r2'));
    await vi.advanceTimersByTimeAsync(10);

    const error = await refreshed;
    expect(error).toBeInstanceOf(SessionReplacedError);
    expect(error).toMatchObject({ code: 'session_replaced' });
    expect('status' in (error as object)).toBe(false);
  });
});

describe('ExtensionApi login and logout abort the refresh flight', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  const noContent = (): Promise<Response> => Promise.resolve(new Response(null, { status: 204 }));

  it('logout aborts the refresh flight in progress', async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch((url) => (isRefreshUrl(url) ? null : noContent()));
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    const attemptSignal = calls.find((call) => isRefreshUrl(call.url))?.init?.signal;
    expect(attemptSignal?.aborted).toBe(false);

    await api.logout();

    expect(attemptSignal?.aborted).toBe(true);
    const error = await refreshed;
    expect(error).toBeInstanceOf(SessionReplacedError);
    expect(calls.filter((call) => isRefreshUrl(call.url))).toHaveLength(1);
    expect(await readSession()).toBeNull();
    expect(vi.getTimerCount()).toBe(0);
  });

  it('a flight aborted by an epoch change rejects session_replaced and not timeout', async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch((url, nth) => {
      if (!isRefreshUrl(url)) {
        return noContent();
      }
      return nth === 1 ? conflict() : null;
    });
    const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([10_000]) });
    stubStorage(signedIn);

    // Abort durante el sleep de un 409: nada más se envía y el motivo es la época.
    const sleeping = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(1000);
    await api.logout();
    await vi.advanceTimersByTimeAsync(20_000);
    expect(await sleeping).toBeInstanceOf(SessionReplacedError);
    expect(calls.filter((call) => isRefreshUrl(call.url))).toHaveLength(1);

    // Abort durante un intento colgado: no se reintenta como `timeout`.
    stubStorage(signedIn);
    const hanging = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.logout();
    await vi.advanceTimersByTimeAsync(20_000);
    expect(await hanging).toBeInstanceOf(SessionReplacedError);
    expect(calls.filter((call) => isRefreshUrl(call.url))).toHaveLength(2);
  });

  it("a previous-epoch flight never sends the new account's refresh token", async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch((url, nth) => {
      if (isLoginUrl(url)) {
        return Promise.resolve(accountB());
      }
      return nth === 1 ? conflict() : Promise.resolve(rotated('rB2'));
    });
    const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([10_000, 10_000]) });
    stubStorage(signedIn);

    const flightA = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(1000);
    await api.login('b@example.com', 'x');
    const flightB = api.refresh();
    await vi.advanceTimersByTimeAsync(30_000);

    await expect(flightB).resolves.toMatchObject({ refreshToken: 'rB2' });
    expect(await flightA).toBeInstanceOf(SessionReplacedError);
    const tokens = calls.filter((call) => isRefreshUrl(call.url)).map(sentRefreshToken);
    expect(tokens).toEqual(['r1', 'rB']);
  });

  it('409 exhaustion of a previous-epoch flight does not clear the new session', async () => {
    vi.useFakeTimers();
    const pending = gate();
    // Fetch que ignora la señal: la respuesta 409 del vuelo viejo llega aunque lo hayan abortado.
    const calls: Call[] = [];
    const fetchFn: typeof fetch = (input, init) => {
      const url = String(input);
      calls.push({ url, init, at: Date.now() });
      return isRefreshUrl(url) ? pending.promise : Promise.resolve(accountB());
    };
    const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([]) });
    stubStorage(signedIn);

    const flightA = api.refresh().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(10);
    await api.login('b@example.com', 'x');
    pending.resolve(jsonResponse({ code: 'refresh_conflict' }, 409));
    await vi.advanceTimersByTimeAsync(10);

    expect(await flightA).toBeInstanceOf(SessionReplacedError);
    expect((await readSession())?.refreshToken).toBe('rB');
  });

  it('every attempt of a flight sends the refresh token read when it started', async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch((_url, nth) =>
      nth < 3 ? conflict() : Promise.resolve(rotated('r2')),
    );
    const api = new ExtensionApi({ fetch: fetchFn, retryPolicy: fixedPolicy([1000, 1000]) });
    stubStorage(signedIn);

    const result = api.refresh();
    await vi.advanceTimersByTimeAsync(500);
    // Otro escritor cambia el token guardado entre dos intentos, sin pasar por login ni logout.
    await writeSession({ ...signedIn, refreshToken: 'r-other' });
    await vi.advanceTimersByTimeAsync(5000);
    await result;

    const tokens = calls.filter((call) => isRefreshUrl(call.url)).map(sentRefreshToken);
    expect(tokens).toEqual(['r1', 'r1', 'r1']);
  });

  it('a logout between opening a flight and reading its token sends no refresh fetch', async () => {
    vi.useFakeTimers();
    const { fetchFn, calls } = scriptedFetch((url) =>
      isRefreshUrl(url) ? Promise.resolve(rotated('r2')) : noContent(),
    );
    const api = new ExtensionApi({ fetch: fetchFn });
    stubStorage(signedIn);

    const refreshed = api.refresh().catch((error: unknown) => error);
    const loggedOut = api.logout();
    await vi.advanceTimersByTimeAsync(10);
    await loggedOut;

    expect(await refreshed).toBeInstanceOf(SessionReplacedError);
    expect(calls.filter((call) => isRefreshUrl(call.url))).toHaveLength(0);
    expect(await readSession()).toBeNull();
  });
});
