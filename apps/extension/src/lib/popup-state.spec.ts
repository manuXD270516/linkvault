import { describe, expect, it, vi } from 'vitest';
import { BACKGROUND_UNAVAILABLE } from './messaging';
import type { ExtensionMessageResult } from './messaging';
import {
  ACTION_MESSAGE_KEYS,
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
      messageKey: 'saveUnconfirmed',
      view: 'save',
    });
    expect(mapActionError('save', {})).toEqual({
      messageKey: 'saveError',
      view: 'save',
    });
  });

  it('mapActionError only returns locale keys and never the failure message', () => {
    const allowed = new Set<string | null>([...ACTION_MESSAGE_KEYS, null]);
    const hostile = { code: 'upstream detail', status: 500, message: 'upstream detail' };
    for (const action of ['login', 'logout', 'save'] as const) {
      const outcome = mapActionError(action, hostile);
      expect(allowed.has(outcome.messageKey)).toBe(true);
      expect(JSON.stringify(outcome)).not.toContain('upstream detail');
    }
  });
});

type Failure = { code?: string; status?: number };
type Outcome = ReturnType<typeof mapActionError>;

const loginView = (messageKey: Outcome['messageKey']): Outcome => ({ messageKey, view: 'login' });
const saveView = (messageKey: Outcome['messageKey']): Outcome => ({ messageKey, view: 'save' });

describe('mapActionError by failure class', () => {
  it.each<[string, Failure, Outcome]>([
    ['401', { status: 401, code: 'invalid_credentials' }, loginView('loginError')],
    ['400', { status: 400, code: 'validation_error' }, loginView('loginError')],
  ])('mapActionError maps login 401 and 400 to loginError (%s)', (_name, failure, expected) => {
    expect(mapActionError('login', failure)).toEqual(expected);
  });

  it.each<[string, Failure, Outcome]>([
    ['network_error', { code: 'network_error' }, loginView('apiUnreachable')],
    ['timeout', { code: 'timeout' }, loginView('apiUnavailable')],
    ['500', { status: 500, code: 'internal_error' }, loginView('apiUnavailable')],
    ['503', { status: 503 }, loginView('apiUnavailable')],
    ['429', { status: 429, code: 'too_many_attempts' }, loginView('tooManyAttempts')],
  ])(
    'mapActionError maps login network_error to apiUnreachable, timeout and 5xx to apiUnavailable and 429 to tooManyAttempts, never to loginError (%s)',
    (_name, failure, expected) => {
      const outcome = mapActionError('login', failure);
      expect(outcome).toEqual(expected);
      expect(outcome.messageKey).not.toBe('loginError');
    },
  );

  it.each<[string, Failure]>([
    ['403', { status: 403, code: 'csrf_header_missing' }],
    ['404', { status: 404 }],
    ['415', { status: 415 }],
    ['no status and no code', {}],
  ])('mapActionError maps other login failures to loginFailed (%s)', (_name, failure) => {
    expect(mapActionError('login', failure)).toEqual(loginView('loginFailed'));
  });

  it.each<[string, Failure, Outcome]>([
    ['timeout', { code: 'timeout' }, saveView('saveUnconfirmed')],
    ['500', { status: 500 }, saveView('saveUnconfirmed')],
    ['502', { status: 502 }, saveView('saveUnconfirmed')],
    ['network_error', { code: 'network_error' }, saveView('apiUnreachable')],
    ['429', { status: 429, code: 'too_many_attempts' }, saveView('saveRateLimited')],
  ])(
    'mapActionError maps save timeout and 5xx to saveUnconfirmed, network_error to apiUnreachable and 429 to saveRateLimited (%s)',
    (_name, failure, expected) => {
      expect(mapActionError('save', failure)).toEqual(expected);
    },
  );

  it.each<[string, Failure]>([
    ['401', { status: 401, code: 'unauthorized' }],
    ['409 refresh_conflict', { status: 409, code: 'refresh_conflict' }],
  ])(
    'mapActionError maps save 401 and 409 refresh_conflict to sessionExpired with the login view (%s)',
    (_name, failure) => {
      expect(mapActionError('save', failure)).toEqual(loginView('sessionExpired'));
    },
  );

  it('mapActionError keeps a 409 without refresh_conflict as saveError', () => {
    expect(mapActionError('save', { status: 409, code: 'other' })).toEqual(
      saveView('saveError'),
    );
  });

  it.each<[string, Failure]>([
    ['timeout', { code: 'timeout' }],
    ['network_error', { code: 'network_error' }],
    ['503', { status: 503 }],
  ])(
    'mapActionError maps logout timeout, network_error and 5xx to the login view without a message (%s)',
    (_name, failure) => {
      expect(mapActionError('logout', failure)).toEqual(loginView(null));
    },
  );

  it('mapActionError maps save session_replaced to the save view without a message', () => {
    expect(mapActionError('save', { code: 'session_replaced' })).toEqual(saveView(null));
  });

  it('mapActionError treats timeout or network_error as transport only without a status', () => {
    expect(mapActionError('login', { code: 'timeout' })).toEqual(loginView('apiUnavailable'));
    expect(mapActionError('login', { code: 'timeout', status: 401 })).toEqual(
      loginView('loginError'),
    );
    expect(mapActionError('save', { code: 'timeout', status: 400 })).toEqual(
      saveView('saveError'),
    );
    expect(mapActionError('save', { code: 'network_error', status: 429 })).toEqual(
      saveView('saveRateLimited'),
    );
  });
});
