import {
  fetchSessionResult,
  listGroups,
  login,
  logout,
  saveLink,
} from '../lib/bridge';
import { getBrowser } from '../lib/browser-api';
import { t } from '../lib/i18n';
import {
  createBootLoader,
  mapActionError,
  resolveBootState,
  type ActionMessageKey,
  type BootState,
} from '../lib/popup-state';
import { mapSaveOutcome } from '../lib/save-link';
import type { GroupListItem } from '../lib/api';

const loginView = mustEl('login-view');
const saveView = mustEl('save-view');
const unavailableView = mustEl('unavailable-view');
const retryBtn = mustEl<HTMLButtonElement>('retry-btn');
const loginSubmit = mustEl<HTMLButtonElement>('login-submit');
const logoutBtn = mustEl<HTMLButtonElement>('logout-btn');
const loginForm = mustEl<HTMLFormElement>('login-form');
const loginError = mustEl('login-error');
const tabUrlEl = mustEl('tab-url');
const noUrlEl = mustEl('no-url');
const destination = mustEl<HTMLSelectElement>('destination');
const saveBtn = mustEl<HTMLButtonElement>('save-btn');
const saveStatus = mustEl('save-status');
const saveError = mustEl('save-error');
const loadingEl = mustEl('global-loading');

let activeTabUrl: string | null = null;

/** Una sola secuencia de `GET_SESSION` para el arranque y para «Reintentar». */
const loadBoot = createBootLoader(fetchSessionResult);

fire(bootstrap);

async function bootstrap(): Promise<void> {
  setLoading(true);
  try {
    applyI18n();
    await showBootState(await loadBoot());
  } catch {
    // Sin `t()`: si la API WebExtension falla, se muestra el texto ES por defecto del HTML.
    await showBootState({ kind: 'unavailable' });
  } finally {
    setLoading(false);
  }
}

async function onRetry(): Promise<void> {
  retryBtn.disabled = true;
  setLoading(true);
  try {
    await showBootState(await loadBoot());
  } catch {
    await showBootState({ kind: 'unavailable' });
  } finally {
    setLoading(false);
    retryBtn.disabled = false;
  }
}

function applyI18n(): void {
  document.querySelectorAll<HTMLElement>('[data-i18n]').forEach((el) => {
    const key = el.dataset['i18n'];
    if (key === undefined) {
      return;
    }
    const message = t(key);
    if (message.length > 0) {
      el.textContent = message;
    }
  });
  const uiLang = getBrowser().i18n.getUILanguage();
  document.documentElement.lang = uiLang.startsWith('en') ? 'en' : 'es';
}

/** Muestra exactamente una de las tres vistas. */
async function showBootState(state: BootState): Promise<void> {
  loginView.classList.toggle('hidden', state.kind !== 'signed_out');
  saveView.classList.toggle('hidden', state.kind !== 'session');
  unavailableView.classList.toggle('hidden', state.kind !== 'unavailable');
  logoutBtn.classList.toggle('hidden', state.kind !== 'session');
  if (state.kind === 'session') {
    await prepareSaveView();
  }
}

async function prepareSaveView(): Promise<void> {
  clearStatus();
  try {
    activeTabUrl = await readActiveTabHttpUrl();
  } catch {
    activeTabUrl = null;
  }
  if (activeTabUrl === null) {
    tabUrlEl.textContent = '';
    noUrlEl.hidden = false;
    saveBtn.disabled = true;
  } else {
    tabUrlEl.textContent = activeTabUrl;
    noUrlEl.hidden = true;
    saveBtn.disabled = false;
  }
  // Sin `await`: el indicador de carga no espera a la lista de grupos.
  fillGroups().catch(() => undefined);
}

async function fillGroups(): Promise<void> {
  const privateLabel = t('destinationPrivate') || 'Lista privada';
  destination.replaceChildren();
  const privateOption = document.createElement('option');
  privateOption.value = '';
  privateOption.textContent = privateLabel;
  destination.append(privateOption);

  let groups: GroupListItem[] = [];
  try {
    groups = await listGroups();
  } catch {
    // Sin grupos (o error de red): solo destino privado.
  }
  for (const group of groups) {
    const option = document.createElement('option');
    option.value = group.id;
    option.textContent = group.name;
    destination.append(option);
  }
  destination.value = '';
}

async function readActiveTabHttpUrl(): Promise<string | null> {
  const tabs = await getBrowser().tabs.query({ active: true, currentWindow: true });
  const url = tabs[0]?.url;
  if (url === undefined || url.length === 0) {
    return null;
  }
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    return null;
  }
  return url;
}

loginForm.addEventListener('submit', (event) => {
  event.preventDefault();
  fire(onLogin);
});

logoutBtn.addEventListener('click', () => {
  fire(onLogout);
});

saveBtn.addEventListener('click', () => {
  fire(onSave);
});

retryBtn.addEventListener('click', () => {
  fire(onRetry);
});

/** Lanza un handler sin dejar una promesa sin manejar. */
function fire(handler: () => Promise<void>): void {
  handler().catch(() => undefined);
}

function showError(el: HTMLElement, key: ActionMessageKey): void {
  el.textContent = t(key);
  el.hidden = false;
}

async function onLogin(): Promise<void> {
  clearStatus();
  const email = mustEl<HTMLInputElement>('email').value.trim();
  const password = mustEl<HTMLInputElement>('password').value;
  setLoading(true);
  saveBtn.disabled = true;
  loginSubmit.disabled = true;
  try {
    const result = await login(email, password);
    if (!result.ok) {
      const outcome = mapActionError('login', result.error);
      if (outcome.messageKey !== null) {
        showError(loginError, outcome.messageKey);
      }
      return;
    }
    await showBootState(resolveBootState(result));
  } catch {
    showError(loginError, 'backgroundUnavailable');
  } finally {
    setLoading(false);
    loginSubmit.disabled = false;
    saveBtn.disabled = activeTabUrl === null;
  }
}

async function onLogout(): Promise<void> {
  clearStatus();
  setLoading(true);
  try {
    const result = await logout();
    if (!result.ok) {
      const outcome = mapActionError('logout', result.error);
      if (outcome.view === 'save') {
        if (outcome.messageKey !== null) {
          showError(saveError, outcome.messageKey);
        }
        return;
      }
    }
    mustEl<HTMLInputElement>('password').value = '';
    await showBootState({ kind: 'signed_out' });
  } catch {
    showError(saveError, 'logoutError');
  } finally {
    setLoading(false);
  }
}

async function onSave(): Promise<void> {
  clearStatus();
  if (activeTabUrl === null) {
    saveError.textContent = t('noTabUrl');
    saveError.hidden = false;
    return;
  }
  const groupId = destination.value === '' ? null : destination.value;
  setLoading(true);
  saveBtn.disabled = true;
  try {
    const response = await saveLink(activeTabUrl, groupId);
    const outcome = mapSaveOutcome(response);
    const primary =
      outcome.primaryMessageKey === 'saveAlreadyThereNamed' &&
      outcome.sharerName !== undefined
        ? t('saveAlreadyThereNamed', outcome.sharerName)
        : t(outcome.primaryMessageKey);
    const parts = [primary];
    if (outcome.alreadyInGroupNames.length > 0) {
      parts.push(t('saveAlreadyInGroups', outcome.alreadyInGroupNames.join(', ')));
    }
    saveStatus.textContent = parts.join(' ');
    saveStatus.hidden = false;
  } catch (error: unknown) {
    const failure = error as { status?: number; code?: string };
    const outcome = mapActionError('save', failure);
    if (outcome.view === 'login') {
      await showBootState({ kind: 'signed_out' });
      if (outcome.messageKey !== null) {
        showError(loginError, outcome.messageKey);
      }
    } else if (outcome.messageKey !== null) {
      showError(saveError, outcome.messageKey);
    }
  } finally {
    setLoading(false);
    saveBtn.disabled = activeTabUrl === null;
  }
}

function clearStatus(): void {
  saveStatus.hidden = true;
  saveStatus.textContent = '';
  saveError.hidden = true;
  saveError.textContent = '';
  loginError.hidden = true;
  loginError.textContent = '';
}

function setLoading(loading: boolean): void {
  loadingEl.hidden = !loading;
}

function mustEl<T extends HTMLElement = HTMLElement>(id: string): T {
  const el = document.getElementById(id);
  if (el === null) {
    throw new Error(`Missing #${id}`);
  }
  return el as T;
}
