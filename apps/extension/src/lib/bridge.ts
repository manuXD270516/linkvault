import { getBrowser } from './browser-api';
import {
  normalizeBackgroundResult,
  type ExtensionMessage,
  type ExtensionMessageResult,
} from './messaging';
import type { ExtensionSession } from './storage';
import type { GroupListItem, SaveLinkApiResponse } from './api';

/** Plazo por intento de `GET_SESSION` (solo lee `storage.local` en el fondo). */
export const SESSION_TIMEOUT_MS = 2000;

function backgroundUnavailable(): ExtensionMessageResult {
  return normalizeBackgroundResult(undefined);
}

/** Nunca rechaza: cualquier fallo del puente se normaliza a `background_unavailable`. */
export async function sendExtensionMessage(
  message: ExtensionMessage,
): Promise<ExtensionMessageResult> {
  try {
    const raw: unknown = await getBrowser().runtime.sendMessage(message);
    return normalizeBackgroundResult(raw);
  } catch {
    return backgroundUnavailable();
  }
}

/** `GET_SESSION` ya normalizado y con plazo de `SESSION_TIMEOUT_MS`. */
export async function fetchSessionResult(): Promise<ExtensionMessageResult> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<ExtensionMessageResult>((resolve) => {
    timer = setTimeout(() => resolve(backgroundUnavailable()), SESSION_TIMEOUT_MS);
  });
  try {
    return await Promise.race([
      sendExtensionMessage({ type: 'GET_SESSION' }),
      timeout,
    ]);
  } finally {
    clearTimeout(timer);
  }
}

export async function getSession(): Promise<ExtensionSession | null> {
  const result = await fetchSessionResult();
  if (!result.ok) {
    return null;
  }
  return (result.data as ExtensionSession | null) ?? null;
}

export async function login(
  email: string,
  password: string,
): Promise<ExtensionMessageResult> {
  return sendExtensionMessage({ type: 'LOGIN', email, password });
}

export async function logout(): Promise<ExtensionMessageResult> {
  return sendExtensionMessage({ type: 'LOGOUT' });
}

export async function listGroups(): Promise<GroupListItem[]> {
  const result = await sendExtensionMessage({ type: 'LIST_GROUPS' });
  if (!result.ok) {
    throw new Error(result.error.message);
  }
  return (result.data as GroupListItem[]) ?? [];
}

export async function saveLink(
  url: string,
  groupId?: string | null,
): Promise<SaveLinkApiResponse> {
  const result = await sendExtensionMessage({ type: 'SAVE_LINK', url, groupId });
  if (!result.ok) {
    const err = new Error(result.error.message) as Error & {
      status?: number;
      code?: string;
    };
    err.status = result.error.status;
    err.code = result.error.code;
    throw err;
  }
  return result.data as SaveLinkApiResponse;
}
