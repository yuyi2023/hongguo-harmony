export type JsonObject = Record<string, Object>;

export function asObject(value: Object | undefined | null): JsonObject | undefined {
  if (value === undefined || value === null) {
    return undefined;
  }
  if (Array.isArray(value)) {
    return undefined;
  }
  return value as JsonObject;
}

export function asArray(value: Object | undefined | null): Object[] | undefined {
  if (value === undefined || value === null) {
    return undefined;
  }
  return Array.isArray(value) ? value as Object[] : undefined;
}

export function field(value: JsonObject | undefined, key: string): Object | undefined {
  return value === undefined ? undefined : value[key];
}

export function asText(value: Object | undefined | null, fallback: string = ''): string {
  if (value === undefined || value === null) {
    return fallback;
  }
  if (typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number' || typeof value === 'boolean') {
    return value.toString();
  }
  return fallback;
}

export function asNumber(value: Object | undefined | null, fallback: number = 0): number {
  if (typeof value === 'number') {
    return Number.isFinite(value) ? value : fallback;
  }
  if (typeof value === 'string') {
    const parsed: number = Number(value);
    return Number.isFinite(parsed) ? parsed : fallback;
  }
  return fallback;
}

export function asBool(value: Object | undefined | null): boolean {
  return value === true;
}

export function textField(value: JsonObject | undefined, key: string, fallback: string = ''): string {
  return asText(field(value, key), fallback).trim();
}

export function numberField(value: JsonObject | undefined, key: string, fallback: number = 0): number {
  return asNumber(field(value, key), fallback);
}

export function boolField(value: JsonObject | undefined, key: string): boolean {
  return asBool(field(value, key));
}

export function objectField(value: JsonObject | undefined, key: string): JsonObject | undefined {
  return asObject(field(value, key));
}

export function arrayField(value: JsonObject | undefined, key: string): Object[] | undefined {
  return asArray(field(value, key));
}

/** 从若干候选字段里取第一个非空文本。 */
export function firstTextField(value: JsonObject | undefined, keys: string[], fallback: string = ''): string {
  for (const key of keys) {
    const text: string = textField(value, key);
    if (text.length > 0) {
      return text;
    }
  }
  return fallback;
}
