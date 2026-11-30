import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

interface LocaleEntry {
  message?: unknown;
}

function readLocale(lang: string): Record<string, LocaleEntry> {
  const path = join(
    import.meta.dirname,
    '../../public/_locales',
    lang,
    'messages.json',
  );
  return JSON.parse(readFileSync(path, 'utf8')) as Record<string, LocaleEntry>;
}

describe('extension locales', () => {
  it('es and en locales define the same keys with non empty messages', () => {
    const es = readLocale('es');
    const en = readLocale('en');
    expect(Object.keys(en).sort()).toEqual(Object.keys(es).sort());
    for (const locale of [es, en]) {
      for (const [key, entry] of Object.entries(locale)) {
        expect(
          typeof entry.message === 'string' && entry.message.trim() !== '',
          `empty message for ${key}`,
        ).toBe(true);
      }
    }
  });
});
