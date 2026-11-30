import { ApiTransportError } from './transport-error';

export interface Deadline {
  /** Se aborta al vencer el plazo. */
  readonly signal: AbortSignal;
  /** `true` si venció el plazo propio. */
  expired(): boolean;
  /** Limpia el temporizador. */
  dispose(): void;
}

/** Plazo con `setTimeout` (controlable con timers falsos; no usa `AbortSignal.timeout`). */
export function createDeadline(ms: number): Deadline {
  const controller = new AbortController();
  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    controller.abort();
  }, ms);
  return {
    signal: controller.signal,
    expired: () => timedOut,
    dispose: () => clearTimeout(timer),
  };
}

/**
 * Espera `promise` o rechaza con `ApiTransportError('timeout')` cuando vence el plazo. No aborta
 * la promesa: sirve para esperar algo que el plazo no debe cancelar.
 */
export function waitWithin<T>(promise: Promise<T>, deadline: Deadline): Promise<T> {
  const { signal } = deadline;
  if (signal.aborted) {
    // La promesa queda manejada para que un rechazo posterior no sea «unhandled».
    promise.catch(() => undefined);
    return Promise.reject(new ApiTransportError('timeout'));
  }
  return new Promise<T>((resolve, reject) => {
    const onAbort = (): void => {
      reject(new ApiTransportError('timeout'));
    };
    signal.addEventListener('abort', onAbort, { once: true });
    promise.then(
      (value) => {
        signal.removeEventListener('abort', onAbort);
        resolve(value);
      },
      (error: unknown) => {
        signal.removeEventListener('abort', onAbort);
        reject(error);
      },
    );
  });
}
