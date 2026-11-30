import { describe, expect, it, vi } from 'vitest';
import {
  createSingleFlight,
  jitteredDelay,
  refreshWithRetries,
  REFRESH_RETRY_DELAYS_MS,
  type RefreshRetryPolicy,
} from './refresh';

describe('createSingleFlight', () => {
  it('comparte una sola promesa in-flight entre llamadas concurrentes', async () => {
    let active = 0;
    let maxActive = 0;
    let runs = 0;
    const gate = deferred<void>();

    const run = createSingleFlight(async () => {
      runs += 1;
      active += 1;
      maxActive = Math.max(maxActive, active);
      await gate.promise;
      active -= 1;
      return 'ok';
    });

    const first = run();
    const second = run();
    expect(runs).toBe(1);
    gate.resolve();
    await expect(Promise.all([first, second])).resolves.toEqual(['ok', 'ok']);
    expect(runs).toBe(1);
    expect(maxActive).toBe(1);

    await expect(run()).resolves.toBe('ok');
    expect(runs).toBe(2);
  });
});

describe('refreshWithRetries', () => {
  it('usa delaysMs del SPA y se detiene tras 3 reintentos 409', async () => {
    const waits: number[] = [];
    const policy: RefreshRetryPolicy = {
      delaysMs: REFRESH_RETRY_DELAYS_MS,
      jitterRatio: 0.5,
      random: () => 0.5,
      sleep: async (ms) => {
        waits.push(ms);
      },
    };
    const refreshOnce = vi.fn(async () => {
      throw { status: 409, code: 'refresh_conflict' };
    });
    const onRetriesExhausted = vi.fn(async () => undefined);

    await expect(
      refreshWithRetries({
        refreshOnce,
        isConflict: (error) =>
          typeof error === 'object' &&
          error !== null &&
          'status' in error &&
          (error as { status: number }).status === 409,
        policy,
        onRetriesExhausted,
      }),
    ).rejects.toEqual({ status: 409, code: 'refresh_conflict' });

    expect(refreshOnce).toHaveBeenCalledTimes(4);
    expect(waits).toEqual([
      jitteredDelay(250, 0.5, 0.5),
      jitteredDelay(500, 0.5, 0.5),
      jitteredDelay(1000, 0.5, 0.5),
    ]);
    expect(onRetriesExhausted).toHaveBeenCalledTimes(1);
  });

  it('devuelve el resultado en cuanto un intento no es conflicto', async () => {
    const policy: RefreshRetryPolicy = {
      delaysMs: REFRESH_RETRY_DELAYS_MS,
      jitterRatio: 0,
      random: () => 0,
      sleep: async () => undefined,
    };
    const refreshOnce = vi
      .fn()
      .mockRejectedValueOnce({ status: 409 })
      .mockResolvedValueOnce('token');

    await expect(
      refreshWithRetries({
        refreshOnce,
        isConflict: (error) =>
          typeof error === 'object' &&
          error !== null &&
          'status' in error &&
          (error as { status: number }).status === 409,
        policy,
      }),
    ).resolves.toBe('token');
    expect(refreshOnce).toHaveBeenCalledTimes(2);
  });
});

function deferred<T>(): {
  promise: Promise<T>;
  resolve: (value: T | PromiseLike<T>) => void;
} {
  let resolve!: (value: T | PromiseLike<T>) => void;
  const promise = new Promise<T>((res) => {
    resolve = res;
  });
  return { promise, resolve };
}

const isStatus409 = (error: unknown): boolean =>
  typeof error === 'object' &&
  error !== null &&
  'status' in error &&
  (error as { status: number }).status === 409;

const isTimeoutError = (error: unknown): boolean =>
  typeof error === 'object' &&
  error !== null &&
  'code' in error &&
  (error as { code: string }).code === 'timeout';

describe('refreshWithRetries with timeouts and an expiring flight', () => {
  function policyWith(waits: number[], delaysMs: readonly number[] = [250, 500, 1000]): RefreshRetryPolicy {
    return {
      delaysMs,
      jitterRatio: 0.5,
      random: () => 0.5,
      sleep: async (ms) => {
        waits.push(ms);
      },
    };
  }

  it('refreshWithRetries retries a timeout once with no delay and then gives up', async () => {
    const waits: number[] = [];
    const refreshOnce = vi.fn(async () => {
      throw { code: 'timeout' };
    });
    const onRetriesExhausted = vi.fn(async () => undefined);

    await expect(
      refreshWithRetries({
        refreshOnce,
        isConflict: isStatus409,
        isTimeout: isTimeoutError,
        policy: policyWith(waits),
        onRetriesExhausted,
      }),
    ).rejects.toEqual({ code: 'timeout' });

    expect(refreshOnce).toHaveBeenCalledTimes(2);
    expect(waits).toEqual([]);
    expect(onRetriesExhausted).not.toHaveBeenCalled();
  });

  it('refreshWithRetries keeps separate counters for timeout and 409', async () => {
    const waits: number[] = [];
    const refreshOnce = vi
      .fn()
      .mockRejectedValueOnce({ code: 'timeout' })
      .mockRejectedValueOnce({ status: 409 })
      .mockRejectedValueOnce({ status: 409 })
      .mockRejectedValueOnce({ status: 409 })
      .mockResolvedValueOnce('token');

    await expect(
      refreshWithRetries({
        refreshOnce,
        isConflict: isStatus409,
        isTimeout: isTimeoutError,
        policy: policyWith(waits),
      }),
    ).resolves.toBe('token');

    expect(refreshOnce).toHaveBeenCalledTimes(5);
    expect(waits).toEqual([250, 500, 1000]);
  });

  it('refreshWithRetries stops before an attempt and after a 409 sleep once the flight expired', async () => {
    // Antes del primer intento.
    const never = vi.fn(async () => 'token');
    await expect(
      refreshWithRetries({
        refreshOnce: never,
        isConflict: isStatus409,
        isTimeout: isTimeoutError,
        policy: policyWith([]),
        expired: () => true,
      }),
    ).rejects.toMatchObject({ code: 'timeout' });
    expect(never).not.toHaveBeenCalled();

    // Después del sleep de un 409: no hay otro intento ni onRetriesExhausted.
    let expired = false;
    const refreshOnce = vi.fn(async () => {
      throw { status: 409 };
    });
    const onRetriesExhausted = vi.fn(async () => undefined);
    const policy: RefreshRetryPolicy = {
      delaysMs: [250, 500, 1000],
      jitterRatio: 0,
      random: () => 0.5,
      sleep: async () => {
        expired = true;
      },
    };
    await expect(
      refreshWithRetries({
        refreshOnce,
        isConflict: isStatus409,
        isTimeout: isTimeoutError,
        policy,
        onRetriesExhausted,
        expired: () => expired,
      }),
    ).rejects.toMatchObject({ code: 'timeout' });
    expect(refreshOnce).toHaveBeenCalledTimes(1);
    expect(onRetriesExhausted).not.toHaveBeenCalled();
  });
});
