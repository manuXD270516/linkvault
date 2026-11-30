import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { ExtBrowser } from './browser-api';
import {
  fetchSessionResult,
  getSession,
  SESSION_TIMEOUT_MS,
  sendExtensionMessage,
} from './bridge';
import { BACKGROUND_UNAVAILABLE } from './messaging';

interface GlobalWithApi {
  chrome?: ExtBrowser;
  browser?: ExtBrowser;
}

const globalApi = globalThis as unknown as GlobalWithApi;
let originalChrome: ExtBrowser | undefined;
let originalBrowser: ExtBrowser | undefined;

function installSendMessage(sendMessage: (message: unknown) => Promise<unknown>) {
  const fake: unknown = { runtime: { sendMessage } };
  globalApi.chrome = fake as ExtBrowser;
  delete globalApi.browser;
}

function replyAfter(ms: number, value: unknown): Promise<unknown> {
  return new Promise((resolve) => setTimeout(() => resolve(value), ms));
}

beforeEach(() => {
  vi.useFakeTimers();
  originalChrome = globalApi.chrome;
  originalBrowser = globalApi.browser;
});

afterEach(() => {
  vi.useRealTimers();
  if (originalChrome === undefined) {
    delete globalApi.chrome;
  } else {
    globalApi.chrome = originalChrome;
  }
  if (originalBrowser === undefined) {
    delete globalApi.browser;
  } else {
    globalApi.browser = originalBrowser;
  }
});

describe('sendExtensionMessage', () => {
  it('sendExtensionMessage maps a rejected sendMessage to background_unavailable', async () => {
    installSendMessage(() =>
      Promise.reject(new Error('Receiving end does not exist')),
    );
    const result = await sendExtensionMessage({ type: 'GET_SESSION' });
    expect(result.ok).toBe(false);
    expect(!result.ok && result.error.code).toBe(BACKGROUND_UNAVAILABLE);
  });

  it('sendExtensionMessage maps an undefined response to background_unavailable', async () => {
    installSendMessage(() => Promise.resolve(undefined));
    const result = await sendExtensionMessage({ type: 'GET_SESSION' });
    expect(!result.ok && result.error.code).toBe(BACKGROUND_UNAVAILABLE);
  });

  it('sendExtensionMessage maps a missing WebExtension API to background_unavailable', async () => {
    delete globalApi.chrome;
    delete globalApi.browser;
    const result = await sendExtensionMessage({ type: 'GET_SESSION' });
    expect(!result.ok && result.error.code).toBe(BACKGROUND_UNAVAILABLE);
  });

  it('sendExtensionMessage keeps a valid background failure unchanged', async () => {
    const failure = {
      ok: false,
      error: { status: 401, code: 'unauthorized', message: 'Unauthorized' },
    };
    installSendMessage(() => Promise.resolve(failure));
    expect(await sendExtensionMessage({ type: 'LOGOUT' })).toEqual(failure);
  });

  it('sendExtensionMessage never copies the sent message or the browser error into the failure', async () => {
    installSendMessage((message) =>
      Promise.reject(new Error(`boom ${JSON.stringify(message)} s3cret-sim`)),
    );
    const result = await sendExtensionMessage({
      type: 'LOGIN',
      email: 'a@b.test',
      password: 's3cret-sim',
    });
    expect(JSON.stringify(result)).not.toContain('s3cret-sim');
    expect(JSON.stringify(result)).not.toContain('boom');
    expect(!result.ok && result.error.code).toBe(BACKGROUND_UNAVAILABLE);
  });
});

describe('fetchSessionResult', () => {
  it('fetchSessionResult returns the background answer at 1999 ms and leaves no pending timers', async () => {
    const answer = { ok: true, data: null };
    installSendMessage(() => replyAfter(SESSION_TIMEOUT_MS - 1, answer));
    const pending = fetchSessionResult();
    await vi.advanceTimersByTimeAsync(SESSION_TIMEOUT_MS - 1);
    expect(await pending).toEqual(answer);
    expect(vi.getTimerCount()).toBe(0);
  });

  it('fetchSessionResult resolves background_unavailable when the answer arrives at 2100 ms', async () => {
    installSendMessage(() => replyAfter(2100, { ok: true, data: null }));
    const pending = fetchSessionResult();
    await vi.advanceTimersByTimeAsync(SESSION_TIMEOUT_MS);
    const result = await pending;
    expect(!result.ok && result.error.code).toBe(BACKGROUND_UNAVAILABLE);
  });
});

describe('getSession', () => {
  it('getSession keeps returning the session or null on top of fetchSessionResult', async () => {
    const session = { user: { id: 'u1' } };
    installSendMessage(() => Promise.resolve({ ok: true, data: session }));
    expect(await getSession()).toEqual(session);
    installSendMessage(() => Promise.resolve({ ok: true, data: null }));
    expect(await getSession()).toBeNull();
    installSendMessage(() => Promise.resolve({ ok: false, error: { message: 'x' } }));
    expect(await getSession()).toBeNull();
  });
});
