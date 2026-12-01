import { describe, expect, it } from 'vitest';
import {
  BACKGROUND_UNAVAILABLE,
  normalizeBackgroundResult,
} from './messaging';

const unavailable = {
  ok: false,
  error: { code: BACKGROUND_UNAVAILABLE, message: 'Background unavailable' },
};

describe('normalizeBackgroundResult', () => {
  it('normalizeBackgroundResult passes a valid ok result through', () => {
    expect(normalizeBackgroundResult({ ok: true, data: { a: 1 } })).toEqual({
      ok: true,
      data: { a: 1 },
    });
    expect(normalizeBackgroundResult({ ok: true })).toEqual({ ok: true });
  });

  it('normalizeBackgroundResult passes a valid failure with status and code through', () => {
    const raw = {
      ok: false,
      error: { status: 401, code: 'unauthorized', message: 'Unauthorized' },
    };
    expect(normalizeBackgroundResult(raw)).toEqual(raw);
  });

  it('normalizeBackgroundResult drops a non numeric status and a non string code', () => {
    const result = normalizeBackgroundResult({
      ok: false,
      error: { status: '401', code: 7, message: 'x' },
    });
    expect(result).toEqual({ ok: false, error: { message: 'x' } });
    expect(result.ok === false && 'status' in result.error).toBe(false);
    expect(result.ok === false && 'code' in result.error).toBe(false);
  });

  it('normalizeBackgroundResult maps undefined and null to background_unavailable', () => {
    expect(normalizeBackgroundResult(undefined)).toEqual(unavailable);
    expect(normalizeBackgroundResult(null)).toEqual(unavailable);
    expect(normalizeBackgroundResult('x')).toEqual(unavailable);
  });

  it('normalizeBackgroundResult maps a non boolean ok to background_unavailable', () => {
    expect(normalizeBackgroundResult({ ok: 'true' })).toEqual(unavailable);
    expect(normalizeBackgroundResult({ ok: 1, data: 1 })).toEqual(unavailable);
    expect(normalizeBackgroundResult({})).toEqual(unavailable);
  });

  it('normalizeBackgroundResult maps a failure without a string error message to background_unavailable', () => {
    expect(normalizeBackgroundResult({ ok: false })).toEqual(unavailable);
    expect(normalizeBackgroundResult({ ok: false, error: null })).toEqual(
      unavailable,
    );
    expect(
      normalizeBackgroundResult({ ok: false, error: { status: 500 } }),
    ).toEqual(unavailable);
    expect(
      normalizeBackgroundResult({ ok: false, error: { message: 3 } }),
    ).toEqual(unavailable);
  });
});

describe('normalizeBackgroundResult transport codes', () => {
  it('normalizeBackgroundResult passes timeout, network_error and session_replaced codes through', () => {
    for (const code of ['timeout', 'network_error', 'session_replaced']) {
      const raw = { ok: false, error: { code, message: 'fixed' } };
      const result = normalizeBackgroundResult(raw);
      expect(result).toEqual(raw);
      expect(result.ok === false && 'status' in result.error).toBe(false);
    }
  });
});
