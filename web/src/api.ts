// Calls to the server. Everything the app does goes through the same API that
// agents and scripts use.

export class ApiError extends Error {
  constructor(public status: number, message: string) { super(message) }
}

/** The server couldn't be reached, so nobody knows whether the call worked. */
export class Unreachable extends Error {}

/** Which browser this is, so a recap can leave out what was done here. */
export const caller = { id: '' }

export interface Answer<T> { data: T; seq: number }

export async function call<T = void>(method: string, path: string, body?: unknown): Promise<Answer<T>> {
  let res: Response
  const form = body instanceof FormData
  try {
    res = await fetch('/api/v1' + path, {
      method, credentials: 'same-origin',
      ...(body !== undefined && { body: form ? body : JSON.stringify(body) }),
      headers: { ...(caller.id && { 'Boardie-Client': caller.id }), ...(body !== undefined && !form && { 'Content-Type': 'application/json' }) },
    })
  } catch {
    throw new Unreachable()
  }
  // What a proxy says when the server is restarting.
  if (res.status === 502 || res.status === 503 || res.status === 504) throw new Unreachable()
  const text = await res.text()
  if (!res.ok) {
    let detail = 'Something went wrong. Try again.'
    try {
      const e = JSON.parse(text)
      detail = e.errors?.[0]?.message ? `${e.detail}: ${e.errors[0].message}` : e.detail || detail
    } catch { /* not from our server */ }
    throw new ApiError(res.status, detail)
  }
  return { data: (text ? JSON.parse(text) : undefined) as T, seq: Number(res.headers.get('Boardie-Seq') ?? 0) }
}

export const get = async <T>(path: string) => (await call<T>('GET', path)).data
