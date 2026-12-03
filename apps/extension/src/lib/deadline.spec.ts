import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createDeadline, waitWithin } from './deadline';
import { ApiTransportError } from './transport-error';

beforeEach(() => {
  vi.useFakeTimers();
});

afterEach(() => {
  vi.useRealTimers();
});

describe('createDeadline', () => {
  it('createDeadline aborts its signal at 15000 ms and not at 14999 ms', () => {
    const deadline = createDeadline(15_000);
    vi.advanceTimersByTime(14_999);
    expect(deadline.signal.aborted).toBe(false);
    expect(deadline.expired()).toBe(false);
    vi.advanceTimersByTime(1);
    expect(deadline.signal.aborted).toBe(true);
    expect(deadline.expired()).toBe(true);
    deadline.dispose();
  });

  it('createDeadline dispose clears the timer and leaves no pending timers', () => {
    const deadline = createDeadline(15_000);
    expect(vi.getTimerCount()).toBe(1);
    deadline.dispose();
    expect(vi.getTimerCount()).toBe(0);
    vi.advanceTimersByTime(20_000);
    expect(deadline.signal.aborted).toBe(false);
  });
});

describe('waitWithin', () => {
  it('waitWithin resolves with the promise when it settles before the deadline', async () => {
    const deadline = createDeadline(15_000);
    const pending = new Promise<string>((resolve) => setTimeout(() => resolve('ok'), 1000));
    const result = waitWithin(pending, deadline);
    await vi.advanceTimersByTimeAsync(1000);
    await expect(result).resolves.toBe('ok');
    deadline.dispose();
    expect(vi.getTimerCount()).toBe(0);
  });

  it('waitWithin rejects with ApiTransportError timeout when the deadline expires first and the promise keeps running', async () => {
    const deadline = createDeadline(15_000);
    let finished = false;
    const pending = new Promise<string>((resolve) =>
      setTimeout(() => {
        finished = true;
        resolve('late');
      }, 20_000),
    );
    const result = waitWithin(pending, deadline);
    const assertion = expect(result).rejects.toMatchObject({
      name: 'ApiTransportError',
      code: 'timeout',
    });
    await vi.advanceTimersByTimeAsync(15_000);
    await assertion;
    expect(finished).toBe(false);
    await vi.advanceTimersByTimeAsync(5000);
    expect(finished).toBe(true);
    deadline.dispose();
  });

  it('waitWithin rejects at once when the signal is already aborted', async () => {
    const deadline = createDeadline(15_000);
    await vi.advanceTimersByTimeAsync(15_000);
    const never = new Promise<string>(() => undefined);
    await expect(waitWithin(never, deadline)).rejects.toBeInstanceOf(ApiTransportError);
    deadline.dispose();
  });

  it('waitWithin does not leave an unhandled rejection when the promise rejects after the deadline', async () => {
    const unhandled: unknown[] = [];
    const onUnhandled = (reason: unknown): void => {
      unhandled.push(reason);
    };
    process.on('unhandledRejection', onUnhandled);
    try {
      const deadline = createDeadline(15_000);
      const pending = new Promise<string>((_resolve, reject) =>
        setTimeout(() => reject(new Error('late failure')), 16_000),
      );
      const result = waitWithin(pending, deadline);
      const assertion = expect(result).rejects.toMatchObject({ code: 'timeout' });
      await vi.advanceTimersByTimeAsync(15_000);
      await assertion;
      await vi.advanceTimersByTimeAsync(1000);
      vi.useRealTimers();
      await new Promise((resolve) => setImmediate(resolve));
      expect(unhandled).toEqual([]);
      deadline.dispose();
    } finally {
      process.off('unhandledRejection', onUnhandled);
    }
  });
});

describe('ApiTransportError', () => {
  it('ApiTransportError takes only a code, sets a fixed message and has no cause', () => {
    const timeout = new ApiTransportError('timeout');
    const network = new ApiTransportError('network_error');
    expect(timeout.code).toBe('timeout');
    expect(timeout.message).toBe('Request timed out');
    expect(network.code).toBe('network_error');
    expect(network.message).toBe('Network error');
    expect(timeout.cause).toBeUndefined();
    expect(ApiTransportError.length).toBe(1);
  });
});
