import { ApiHttpError } from './api';
import type { ExtensionMessageResult } from './messaging';
import { SessionReplacedError, ApiTransportError } from './transport-error';

/**
 * Convierte un error del fondo en el fallo que viaja al popup. Los fallos de transporte y de sesión
 * reemplazada no llevan `status`; cualquier otro error pierde su texto (puede traer detalles internos).
 */
export function toMessageFailure(error: unknown): ExtensionMessageResult {
  if (error instanceof ApiHttpError) {
    return {
      ok: false,
      error: { status: error.status, code: error.code, message: error.message },
    };
  }
  if (error instanceof ApiTransportError || error instanceof SessionReplacedError) {
    return { ok: false, error: { code: error.code, message: error.message } };
  }
  return { ok: false, error: { message: 'Unknown error' } };
}
