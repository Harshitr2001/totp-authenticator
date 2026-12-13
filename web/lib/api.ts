const TOKEN_KEY = "totp-demo-token";

export const getToken = () =>
  typeof window === "undefined" ? null : localStorage.getItem(TOKEN_KEY);
export const setToken = (t: string) => localStorage.setItem(TOKEN_KEY, t);
export const clearToken = () => localStorage.removeItem(TOKEN_KEY);

export class ApiError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export async function api<T = Record<string, unknown>>(
  path: string,
  body?: unknown,
  method = body === undefined ? "GET" : "POST",
): Promise<T> {
  const headers: Record<string, string> = {};
  if (body !== undefined) headers["Content-Type"] = "application/json";
  const token = getToken();
  if (token) headers["Authorization"] = `Bearer ${token}`;

  const res = await fetch(`/api${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (res.status === 204) return {} as T;
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new ApiError(res.status, data.error ?? `Request failed (${res.status})`);
  return data as T;
}

export type Me = {
  username: string;
  totp_enabled: boolean;
  recovery_codes_remaining: number;
  debug: boolean;
};

/** Set after a recovery-code login so the dashboard can show a warning. */
export const RECOVERY_NOTICE_KEY = "totp-demo-recovery-notice";
export type Setup = {
  secret: string;
  otpauth_uri: string;
  issuer: string;
  account: string;
  algorithm: string;
  digits: number;
  period: number;
};
