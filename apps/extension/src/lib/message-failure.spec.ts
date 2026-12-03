import { describe, expect, it } from 'vitest';
import { ApiHttpError } from './api';
import { toMessageFailure } from './message-failure';
import { ApiTransportError, SessionReplacedError } from './transport-error';

describe('toMessageFailure', () => {
  it('toMessageFailure keeps status, code and message of an ApiHttpError', () => {
    expect(toMessageFailure(new ApiHttpError(429, 'too_many_attempts'))).toEqual({
      ok: false,
      error: { status: 429, code: 'too_many_attempts', message: 'too_many_attempts' },
    });
  });

  it('toMessageFailure maps ApiTransportError timeout and network_error to their code without status', () => {
    for (const code of ['timeout', 'network_error'] as const) {
      const result = toMessageFailure(new ApiTransportError(code));
      expect(result.ok).toBe(false);
      expect(result.ok === false && 'status' in result.error).toBe(false);
      expect(result).toMatchObject({ ok: false, error: { code } });
    }
  });

  it('toMessageFailure maps SessionReplacedError to session_replaced without status', () => {
    const result = toMessageFailure(new SessionReplacedError());
    expect(result).toEqual({
      ok: false,
      error: { code: 'session_replaced', message: 'Session replaced' },
    });
    expect(result.ok === false && 'status' in result.error).toBe(false);
  });

  it('toMessageFailure maps any other error to a fixed message without copying it', () => {
    const result = toMessageFailure(new Error('s3cret-sim'));
    expect(result).toEqual({ ok: false, error: { message: 'Unknown error' } });
    expect(JSON.stringify(result)).not.toContain('s3cret-sim');
    expect(toMessageFailure('s3cret-sim')).toEqual({
      ok: false,
      error: { message: 'Unknown error' },
    });
  });
});
