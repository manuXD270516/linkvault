import { BACKGROUND_UNAVAILABLE } from './messaging';
import type { ExtensionMessageResult } from './messaging';
import { createSingleFlight } from './refresh';
import type { ExtensionSession } from './storage';

/** Estado de arranque del popup. Solo `ok: true` con `null` es «sin sesión». */
export type BootState =
  | { kind: 'session'; session: ExtensionSession }
  | { kind: 'signed_out' }
  | { kind: 'unavailable' };

/** Esperas entre los 3 intentos de `GET_SESSION` al arrancar. */
export const BOOTSTRAP_RETRY_DELAYS_MS: readonly number[] = [300, 700];

export interface BootPolicy {
  readonly delaysMs: readonly number[];
  readonly sleep: (ms: number) => Promise<void>;
}

export const DEFAULT_BOOT_POLICY: BootPolicy = {
  delaysMs: BOOTSTRAP_RETRY_DELAYS_MS,
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
};

function isSessionShape(data: unknown): data is ExtensionSession {
  if (typeof data !== 'object' || data === null) {
    return false;
  }
  const user = (data as { user?: unknown }).user;
  return typeof user === 'object' && user !== null;
}

export function resolveBootState(result: ExtensionMessageResult): BootState {
  if (!result.ok) {
    return { kind: 'unavailable' };
  }
  if (result.data === null || result.data === undefined) {
    return { kind: 'signed_out' };
  }
  if (isSessionShape(result.data)) {
    return { kind: 'session', session: result.data };
  }
  return { kind: 'unavailable' };
}

function isBackgroundUnavailable(result: ExtensionMessageResult): boolean {
  return !result.ok && result.error.code === BACKGROUND_UNAVAILABLE;
}

/**
 * Hasta `delaysMs.length + 1` intentos de `GET_SESSION`. Reintenta solo ante
 * `background_unavailable`; cualquier otro resultado corta.
 */
export async function loadBootState(
  fetchSession: () => Promise<ExtensionMessageResult>,
  policy: BootPolicy = DEFAULT_BOOT_POLICY,
): Promise<BootState> {
  for (let attempt = 0; ; attempt++) {
    const result = await fetchSession();
    if (!isBackgroundUnavailable(result)) {
      return resolveBootState(result);
    }
    const delay = policy.delaysMs[attempt];
    if (delay === undefined) {
      return { kind: 'unavailable' };
    }
    await policy.sleep(delay);
  }
}

/** Arranque y «Reintentar» comparten una sola secuencia en vuelo. */
export function createBootLoader(
  fetchSession: () => Promise<ExtensionMessageResult>,
  policy: BootPolicy = DEFAULT_BOOT_POLICY,
): () => Promise<BootState> {
  return createSingleFlight(() => loadBootState(fetchSession, policy));
}

export type ActionKind = 'login' | 'logout' | 'save';

export type ActionMessageKey =
  | 'backgroundUnavailable'
  | 'loginError'
  | 'sessionExpired'
  | 'saveError'
  | 'logoutError';

export interface ActionErrorOutcome {
  /** Clave de `_locales`; `null` si no hay mensaje que mostrar. */
  messageKey: ActionMessageKey | null;
  /** Vista que queda visible tras el fallo. */
  view: 'login' | 'save';
}

/** Elige texto y vista tras un fallo; nunca devuelve el `message` recibido. */
export function mapActionError(
  action: ActionKind,
  failure: { code?: string; status?: number },
): ActionErrorOutcome {
  const unavailable = failure.code === BACKGROUND_UNAVAILABLE;
  switch (action) {
    case 'login':
      return {
        messageKey: unavailable ? 'backgroundUnavailable' : 'loginError',
        view: 'login',
      };
    case 'save':
      if (unavailable) {
        return { messageKey: 'backgroundUnavailable', view: 'save' };
      }
      if (failure.status === 401) {
        return { messageKey: 'sessionExpired', view: 'login' };
      }
      return { messageKey: 'saveError', view: 'save' };
    case 'logout':
      return unavailable
        ? { messageKey: 'logoutError', view: 'save' }
        : { messageKey: null, view: 'login' };
  }
}
