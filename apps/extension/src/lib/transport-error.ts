import { API_NETWORK_ERROR, API_TIMEOUT } from './messaging';

export type ApiTransportCode = typeof API_TIMEOUT | typeof API_NETWORK_ERROR;

const TRANSPORT_MESSAGES: Record<ApiTransportCode, string> = {
  [API_TIMEOUT]: 'Request timed out',
  [API_NETWORK_ERROR]: 'Network error',
};

/**
 * Fallo de transporte (plazo vencido o red). Solo guarda el `code` y un `message` fijo: nunca el
 * error original ni una `cause`, que podrían llevar la URL o datos de la petición.
 */
export class ApiTransportError extends Error {
  constructor(readonly code: ApiTransportCode) {
    super(TRANSPORT_MESSAGES[code]);
    this.name = 'ApiTransportError';
  }
}
