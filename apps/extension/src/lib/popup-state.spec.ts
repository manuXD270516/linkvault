import { describe, expect, it, vi } from 'vitest';
import { BACKGROUND_UNAVAILABLE } from './messaging';
import type { ExtensionMessageResult } from './messaging';
import {
  createBootLoader,
  loadBootState,
  mapActionError,
  resolveBootState,
  type BootPolicy,
} from './popup-state';

const session = {
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 1,
  user: { id: 'u1', email: 'a@b.test', displayName: 'A' },
};
const okSession: ExtensionMessageResult = { ok: true, data: session };
const okNull: ExtensionMessageResult = { ok: true, data: null };
const unavailable: ExtensionMessageResult = {
  ok: false,
  error: { code: BACKGROUND_UNAVAILABLE, message: 'Background unavailable' },
};

function policy(): BootPolicy & { waits: number[] } {
  const waits: number[] = [];
  return {
    waits,
    delaysMs: [300, 700],
    sleep: (ms) => {
      waits.push(ms);
      return Promise.resolve();
    },
  };
}

describe('resolveBootState', () => {
  it('resolveBootState returns session for ok with a user object', () => {
    expect(resolveBootState(okSession)).toEqual({ kind: 'session', session });
  });

  it('resolveBootState returns signed_out only for ok with null data', () => {
    expect(resolveBootState(okNull)).toEqual({ kind: 'signed_out' });
    expect(resolveBootState({ ok: true })).toEqual({ kind: 'signed_out' });
    expect(resolveBootState({ ok: true, data: 'x' })).toEqual({
      kind: 'unavailable',
    });
    expect(resolveBootState({ ok: true, data: {} })).toEqual({
      kind: 'unavailable',
    });
  });

  it('resolveBootState returns unavailable for ok false with any code', () => {
    expect(resolveBootState(unavailable)).toEqual({ kind: 'unavailable' });
    expect(
      resolveBootState({ ok: false, error: { message: 'Unknown error' } }),
    ).toEqual({ kind: 'unavailable' });
    expect(
      resolveBootState({
        ok: false,
        error: { status: 401, code: 'unauthorized', message: 'x' },
      }),
    ).toEqual({ kind: 'unavailable' });
  });
});

describe('loadBootState', () => {
  it('loadBootState returns unavailable after a single call for ok with malformed data', async () => {
    const fetchSession = vi.fn(() =>
      Promise.resolve<ExtensionMessageResult>({ ok: true, data: 'x' }),
    );
    const p = policy();
    expect(await loadBootState(fetchSession, p)).toEqual({
      kind: 'unavailable',
    });
    expect(fetchSession).toHaveBeenCalledTimes(1);
    expect(p.waits).toEqual([]);
  });

  it('loadBootState retries background_unavailable with 300 and 700 ms and stops after 3 attempts', async () => {
    const fetchSession = vi.fn(() => Promise.resolve(unavailable));
    const p = policy();
    expect(await loadBootState(fetchSession, p)).toEqual({
      kind: 'unavailable',
    });
    expect(p.waits).toEqual([300, 700]);
    expect(fetchSession).toHaveBeenCalledTimes(3);
  });

  it('loadBootState stops at the first ok result', async () => {
    const fetchSession = vi
      .fn<() => Promise<ExtensionMessageResult>>()
      .mockResolvedValueOnce(unavailable)
      .mockResolvedValueOnce(unavailable)
      .mockResolvedValueOnce(okSession);
    expect(await loadBootState(fetchSession, policy())).toEqual({
      kind: 'session',
      session,
    });
    expect(fetchSession).toHaveBeenCalledTimes(3);
  });

  it('loadBootState does not retry a non background_unavailable failure', async () => {
    const fetchSession = vi.fn(() =>
      Promise.resolve<ExtensionMessageResult>({
        ok: false,
        error: { message: 'Unknown error' },
      }),
    );
    expect(await loadBootState(fetchSession, policy())).toEqual({
      kind: 'unavailable',
    });
    expect(fetchSession).toHaveBeenCalledTimes(1);
  });
});

describe('createBootLoader', () => {
  it('createBootLoader shares one sequence between concurrent calls', async () => {
    const fetchSession = vi.fn(() => Promise.resolve(unavailable));
    const load = createBootLoader(fetchSession, policy());
    const [a, b] = await Promise.all([load(), load()]);
    expect(fetchSession.mock.calls.length).toBeLessThanOrEqual(3);
    expect(a).toEqual({ kind: 'unavailable' });
    expect(b).toBe(a);
    // Tras terminar, una pulsación nueva arranca otra secuencia.
    await load();
    expect(fetchSession).toHaveBeenCalledTimes(6);
  });
});

describe('mapActionError', () => {
  it('mapActionError maps background_unavailable on logout to logoutError and keeps the save view', () => {
    expect(
      mapActionError('logout', { code: BACKGROUND_UNAVAILABLE }),
    ).toEqual({ messageKey: 'logoutError', view: 'save' });
  });

  it('mapActionError maps other logout failures to the login view', () => {
    expect(mapActionError('logout', { code: 'api_error', status: 500 })).toEqual(
      { messageKey: null, view: 'login' },
    );
    expect(mapActionError('logout', {})).toEqual({
      messageKey: null,
      view: 'login',
    });
  });

  it('mapActionError maps login failures to backgroundUnavailable or loginError by code', () => {
    expect(mapActionError('login', { code: BACKGROUND_UNAVAILABLE })).toEqual({
      messageKey: 'backgroundUnavailable',
      view: 'login',
    });
    expect(mapActionError('login', { status: 401 })).toEqual({
      messageKey: 'loginError',
      view: 'login',
    });
  });

  it('mapActionError maps save 401 to sessionExpired with the login view and other failures to saveError', () => {
    expect(mapActionError('save', { status: 401 })).toEqual({
      messageKey: 'sessionExpired',
      view: 'login',
    });
    expect(mapActionError('save', { code: BACKGROUND_UNAVAILABLE })).toEqual({
      messageKey: 'backgroundUnavailable',
      view: 'save',
    });
    expect(mapActionError('save', { status: 500 })).toEqual({
      messageKey: 'saveError',
      view: 'save',
    });
    expect(mapActionError('save', {})).toEqual({
      messageKey: 'saveError',
      view: 'save',
    });
  });

  it('mapActionError only returns locale keys and never the failure message', () => {
    const allowed = new Set([
      null,
      'backgroundUnavailable',
      'logoutError',
      'loginError',
      'sessionExpired',
      'saveError',
    ]);
    const hostile = { code: 'upstream detail', status: 500, message: 'upstream detail' };
    for (const action of ['login', 'logout', 'save'] as const) {
      const outcome = mapActionError(action, hostile);
      expect(allowed.has(outcome.messageKey)).toBe(true);
      expect(JSON.stringify(outcome)).not.toContain('upstream detail');
    }
  });
});
