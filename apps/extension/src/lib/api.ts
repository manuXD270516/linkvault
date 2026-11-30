import { apiUrl } from './config';
import { CSRF_HEADER_VALUE, csrfHeaders } from './csrf';
import { createDeadline, waitWithin, type Deadline } from './deadline';
import { refreshWithRetries, type RefreshRetryPolicy } from './refresh';
import {
  clearSession,
  readSession,
  writeSession,
  type ExtensionSession,
  type ExtensionUser,
} from './storage';
import { buildSaveLinkRequest, type SaveLinkOutcomeInput } from './save-link';
import { ApiTransportError, SessionReplacedError } from './transport-error';

export { ApiTransportError };

/** Plazo de cada operación del fondo que llama a la API (D1). */
export const API_OPERATION_TIMEOUT_MS = 15_000;

/** Plazo de cada intento de refresh; el reintento inmediato cae dentro de la ventana de ADR-072. */
export const REFRESH_ATTEMPT_TIMEOUT_MS = 5_000;

/** Fin duro del refresh entero (todos sus intentos y esperas de `409`). */
export const REFRESH_FLIGHT_TIMEOUT_MS = 25_000;

/** Respuesta de login/refresh de extensión (tokens en body; sin cookie). */
export interface ExtensionAuthResponse {
  accessToken: string;
  expiresIn: number;
  refreshToken: string;
  user: ExtensionUser & Record<string, unknown>;
}

export interface GroupListItem {
  id: string;
  name: string;
}

export interface SaveLinkApiResponse extends SaveLinkOutcomeInput {
  created: boolean;
  link: { id: string };
}

export class ApiHttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string | undefined,
    message?: string,
  ) {
    super(message ?? code ?? `HTTP ${status}`);
    this.name = 'ApiHttpError';
  }
}

export function isTransportTimeout(error: unknown): boolean {
  return error instanceof ApiTransportError && error.code === 'timeout';
}

/** Traduce el abort de un vuelo por su motivo: `epoch` es sesión reemplazada; `cap`, plazo vencido. */
function flightAbortError(signal: AbortSignal): Error {
  return signal.reason === 'epoch'
    ? new SessionReplacedError()
    : new ApiTransportError('timeout');
}

export function isRefreshConflict(error: unknown): boolean {
  return error instanceof ApiHttpError && error.status === 409 && error.code === 'refresh_conflict';
}

export function sessionFromAuthResponse(
  body: ExtensionAuthResponse,
  nowMs: number = Date.now(),
): ExtensionSession {
  return {
    accessToken: body.accessToken,
    refreshToken: body.refreshToken,
    accessExpiresAt: nowMs + body.expiresIn * 1000,
    user: {
      id: body.user.id,
      email: body.user.email,
      displayName: body.user.displayName,
    },
  };
}

type FetchLike = typeof fetch;

interface RefreshFlight {
  /** Época de sesión con que se abrió; solo se reutiliza dentro de ella. */
  readonly epoch: number;
  readonly controller: AbortController;
  readonly promise: Promise<ExtensionSession>;
}

export interface ExtensionApiDeps {
  fetch?: FetchLike;
  retryPolicy?: RefreshRetryPolicy;
}

/**
 * Cliente HTTP de la extensión. El refresh single-flight vive aquí (y solo se instancia en el
 * service worker) para que popup y background no disparen rotaciones concurrentes.
 */
export class ExtensionApi {
  private readonly fetchFn: FetchLike;
  private readonly retryPolicy: RefreshRetryPolicy | undefined;
  /** Refresh en vuelo (mutex single-flight); `null` si no hay ninguno. */
  private flight: RefreshFlight | null = null;
  /** Sube con cada logout y con cada login aceptado por la API; solo vive en memoria. */
  private sessionEpoch = 0;

  constructor(deps: ExtensionApiDeps = {}) {
    this.fetchFn = deps.fetch ?? fetch.bind(globalThis);
    this.retryPolicy = deps.retryPolicy;
  }

  async login(email: string, password: string): Promise<ExtensionSession> {
    const deadline = createDeadline(API_OPERATION_TIMEOUT_MS);
    try {
      const body = await this.postJson<ExtensionAuthResponse>(
        '/api/auth/extension/login',
        { email, password },
        { csrf: true, deadline },
      );
      const session = sessionFromAuthResponse(body);
      // La época sube solo con un login aceptado, y justo antes de escribir (sin `await` en medio).
      this.sessionEpoch += 1;
      this.flight?.controller.abort('epoch');
      await writeSession(session);
      return session;
    } finally {
      deadline.dispose();
    }
  }

  async logout(): Promise<void> {
    this.sessionEpoch += 1;
    this.flight?.controller.abort('epoch');
    const deadline = createDeadline(API_OPERATION_TIMEOUT_MS);
    try {
      const session = await readSession();
      if (session !== null) {
        await this.postJson<null>(
          '/api/auth/extension/logout',
          { refreshToken: session.refreshToken },
          { csrf: true, acceptEmpty: true, deadline },
        );
      }
    } finally {
      deadline.dispose();
      await clearSession();
    }
  }

  /** Refresh single-flight + reintentos 409; espera como mucho el plazo de la operación. */
  async refresh(): Promise<ExtensionSession> {
    const deadline = createDeadline(API_OPERATION_TIMEOUT_MS);
    try {
      return await waitWithin(this.runRefresh(), deadline);
    } finally {
      deadline.dispose();
    }
  }

  async listGroups(): Promise<GroupListItem[]> {
    const deadline = createDeadline(API_OPERATION_TIMEOUT_MS);
    try {
      const data = await this.authorizedJson<GroupListItem[]>(
        'GET',
        '/api/groups',
        undefined,
        deadline,
      );
      return data.map((group) => ({ id: group.id, name: group.name }));
    } finally {
      deadline.dispose();
    }
  }

  async saveLink(url: string, groupId?: string | null): Promise<SaveLinkApiResponse> {
    const body = buildSaveLinkRequest(url, groupId);
    const deadline = createDeadline(API_OPERATION_TIMEOUT_MS);
    try {
      return await this.authorizedJson<SaveLinkApiResponse>(
        'POST',
        '/api/links',
        body,
        deadline,
      );
    } finally {
      deadline.dispose();
    }
  }

  /**
   * Abre el vuelo de refresh, o devuelve el que ya está abierto. El vuelo tiene su propio tope y no
   * recibe nunca el plazo de quien lo espera: si esa operación vence, deja de esperar y el refresh sigue.
   */
  private runRefresh(): Promise<ExtensionSession> {
    if (this.flight !== null && this.flight.epoch === this.sessionEpoch) {
      return this.flight.promise;
    }
    const epoch = this.sessionEpoch;
    const controller = new AbortController();
    const cap = setTimeout(() => controller.abort('cap'), REFRESH_FLIGHT_TIMEOUT_MS);
    const flight: RefreshFlight = {
      epoch,
      controller,
      promise: this.executeFlight(controller.signal, epoch).finally(() => {
        clearTimeout(cap);
        if (this.flight === flight) {
          this.flight = null;
        }
      }),
    };
    this.flight = flight;
    return flight.promise;
  }

  /** Cuerpo del vuelo: lee el refresh token una sola vez y lo usa en todos sus intentos. */
  private async executeFlight(
    flightSignal: AbortSignal,
    epoch: number,
  ): Promise<ExtensionSession> {
    const session = await readSession();
    if (flightSignal.aborted) {
      throw flightAbortError(flightSignal);
    }
    if (session === null) {
      throw new ApiHttpError(401, 'invalid_refresh', 'No session');
    }
    const { refreshToken } = session;
    return refreshWithRetries({
      refreshOnce: () => this.refreshOnce(flightSignal, epoch, refreshToken),
      isConflict: isRefreshConflict,
      isTimeout: isTransportTimeout,
      expired: () => flightSignal.aborted && flightSignal.reason === 'cap',
      policy: this.retryPolicy,
      onRetriesExhausted: async () => {
        // Un vuelo de otra época nunca borra la sesión nueva (la comprobación y la llamada, en el mismo tick).
        if (epoch === this.sessionEpoch) {
          await clearSession();
        }
      },
    });
  }

  private async refreshOnce(
    flightSignal: AbortSignal,
    epoch: number,
    refreshToken: string,
  ): Promise<ExtensionSession> {
    if (flightSignal.aborted) {
      throw flightAbortError(flightSignal);
    }
    const deadline = createDeadline(REFRESH_ATTEMPT_TIMEOUT_MS, flightSignal);
    try {
      let body: ExtensionAuthResponse;
      try {
        body = await this.postJson<ExtensionAuthResponse>(
          '/api/auth/extension/refresh',
          { refreshToken },
          { csrf: true, deadline },
        );
      } catch (error: unknown) {
        // Comparar la época y llamar a `clearSession` va en el mismo tick: nada se cuela en medio.
        if (
          error instanceof ApiHttpError &&
          error.status === 401 &&
          !flightSignal.aborted &&
          epoch === this.sessionEpoch
        ) {
          await clearSession();
        }
        throw error;
      }
      const next = sessionFromAuthResponse(body);
      // Pasado el tope, o con la sesión reemplazada, no se escribe nada; comprobar y escribir, en el mismo tick.
      if (flightSignal.aborted) {
        throw flightAbortError(flightSignal);
      }
      if (epoch !== this.sessionEpoch) {
        throw new SessionReplacedError();
      }
      await writeSession(next);
      return next;
    } catch (error: unknown) {
      // Un abort del vuelo manda sobre cualquier otra clasificación del intento.
      if (flightSignal.aborted) {
        throw flightAbortError(flightSignal);
      }
      if (epoch !== this.sessionEpoch) {
        throw new SessionReplacedError();
      }
      throw error;
    } finally {
      deadline.dispose();
    }
  }

  private async authorizedJson<T>(
    method: 'GET' | 'POST',
    path: string,
    body: unknown,
    deadline: Deadline,
  ): Promise<T> {
    const attempt = async (retried: boolean): Promise<T> => {
      const session = await readSession();
      if (session === null) {
        throw new ApiHttpError(401, 'unauthorized', 'Not signed in');
      }
      try {
        return await this.requestJson<T>(method, path, body, {
          authorization: `Bearer ${session.accessToken}`,
          deadline,
        });
      } catch (error: unknown) {
        if (
          !retried &&
          error instanceof ApiHttpError &&
          error.status === 401
        ) {
          if (deadline.expired()) {
            throw new ApiTransportError('timeout');
          }
          await waitWithin(this.runRefresh(), deadline);
          return attempt(true);
        }
        throw error;
      }
    };
    return attempt(false);
  }

  private async postJson<T>(
    path: string,
    body: unknown,
    options: { csrf: boolean; acceptEmpty?: boolean; deadline?: Deadline },
  ): Promise<T> {
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
    };
    if (options.csrf) {
      Object.assign(headers, csrfHeaders());
    }
    return this.requestJson<T>('POST', path, body, {
      extraHeaders: headers,
      acceptEmpty: options.acceptEmpty,
      deadline: options.deadline,
    });
  }

  private async requestJson<T>(
    method: 'GET' | 'POST',
    path: string,
    body: unknown | undefined,
    options: {
      authorization?: string;
      extraHeaders?: Record<string, string>;
      acceptEmpty?: boolean;
      deadline?: Deadline;
    } = {},
  ): Promise<T> {
    const headers: Record<string, string> = { ...(options.extraHeaders ?? {}) };
    if (options.authorization !== undefined) {
      headers['Authorization'] = options.authorization;
    }
    if (method === 'POST' && headers['Content-Type'] === undefined) {
      headers['Content-Type'] = 'application/json';
    }
    // Defensa en profundidad: toda ruta auth extensión lleva CSRF aunque el caller lo omita.
    if (path.includes('/api/auth/') && headers['X-Requested-With'] === undefined) {
      headers['X-Requested-With'] = CSRF_HEADER_VALUE;
    }

    const { deadline } = options;
    let response: Response;
    try {
      response = await this.fetchFn(apiUrl(path), {
        method,
        headers,
        body: method === 'POST' ? JSON.stringify(body ?? null) : undefined,
        signal: deadline?.signal,
      });
    } catch {
      // Se clasifica por el plazo propio; el error del navegador se descarta (puede llevar la URL).
      throw new ApiTransportError(deadline?.expired() === true ? 'timeout' : 'network_error');
    }

    if (response.status === 204 || options.acceptEmpty) {
      if (!response.ok && response.status !== 204) {
        throw await this.toError(response);
      }
      return undefined as T;
    }

    if (!response.ok) {
      throw await this.toError(response);
    }

    try {
      return (await response.json()) as T;
    } catch (error: unknown) {
      if (deadline?.expired() === true) {
        throw new ApiTransportError('timeout');
      }
      throw error;
    }
  }

  private async toError(response: Response): Promise<ApiHttpError> {
    let code: string | undefined;
    try {
      const payload = (await response.json()) as { code?: string };
      code = typeof payload.code === 'string' ? payload.code : undefined;
    } catch {
      code = undefined;
    }
    return new ApiHttpError(response.status, code);
  }
}
