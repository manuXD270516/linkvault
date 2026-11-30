import { afterEach, describe, expect, it, vi } from 'vitest';
import { CSRF_HEADER_NAME, CSRF_HEADER_VALUE } from './csrf';
import {
  API_OPERATION_TIMEOUT_MS,
  ApiHttpError,
  ApiTransportError,
  ExtensionApi,
  sessionFromAuthResponse,
} from './api';
import { readSession } from './storage';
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
      const onAbort = (): void => reject(new DOMException("Aborted", "AbortError"));
      if (signal?.aborted === true) {
        onAbort();
        return;
      }
      signal?.addEventListener("abort", onAbort, { once: true });
      const result = respond(url, init);
      if (result !== null) {
        result.then(resolve, reject);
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
