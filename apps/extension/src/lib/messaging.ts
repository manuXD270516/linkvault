/** Mensajes del popup ↔ service worker. El refresh solo corre en el SW (single-flight). */
export type ExtensionMessage =
  | { type: 'GET_SESSION' }
  | { type: 'LOGIN'; email: string; password: string }
  | { type: 'LOGOUT' }
  | { type: 'REFRESH' }
  | { type: 'LIST_GROUPS' }
  | { type: 'SAVE_LINK'; url: string; groupId?: string | null };

export type ExtensionMessageResult =
  | { ok: true; data?: unknown }
  | { ok: false; error: { status?: number; code?: string; message: string } };

/** Fallos de transporte contra la API: siempre sin `status`. */
export const API_TIMEOUT = 'timeout';
export const API_NETWORK_ERROR = 'network_error';

/** El refresh terminó porque se cerró o reemplazó la sesión mientras corría (sin `status`). */
export const SESSION_REPLACED = 'session_replaced';

/** Código del fallo cuando el fondo no existe, no responde o responde algo inválido. */
export const BACKGROUND_UNAVAILABLE = 'background_unavailable';

function backgroundUnavailable(): ExtensionMessageResult {
  return {
    ok: false,
    error: { code: BACKGROUND_UNAVAILABLE, message: 'Background unavailable' },
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

/**
 * Valida la respuesta cruda del fondo. Todo lo que no sea un `ExtensionMessageResult` válido
 * se convierte en `background_unavailable` con un mensaje fijo (nunca se copia el error crudo).
 */
export function normalizeBackgroundResult(
  raw: unknown,
): ExtensionMessageResult {
  if (!isRecord(raw) || typeof raw['ok'] !== 'boolean') {
    return backgroundUnavailable();
  }
  if (raw['ok']) {
    return 'data' in raw ? { ok: true, data: raw['data'] } : { ok: true };
  }
  const error = raw['error'];
  if (!isRecord(error) || typeof error['message'] !== 'string') {
    return backgroundUnavailable();
  }
  const failure: { status?: number; code?: string; message: string } = {
    message: error['message'],
  };
  if (typeof error['status'] === 'number') {
    failure.status = error['status'];
  }
  if (typeof error['code'] === 'string') {
    failure.code = error['code'];
  }
  return { ok: false, error: failure };
}
