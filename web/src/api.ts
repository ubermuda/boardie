// Calls to the server. Everything the app does goes through the same API that
// agents and scripts use.

export class ApiError extends Error {
  constructor(public status: number, message: string) { super(message) }
}

/** The server couldn't be reached, so nobody knows whether the call worked. */
export class Unreachable extends Error {}

export interface Answer<T> { data: T; seq: number }

/** How many calls that change something are on their way, and how many have ended. */
export const changing = { now: 0, ended: 0 }

/** `last` is for a call that has to arrive even if the page closes, and `stop` ends one. */
export async function call<T = void>(method: string, path: string, body?: unknown, last = false, stop?: AbortSignal): Promise<Answer<T>> {
  let res: Response
  const form = body instanceof FormData, changes = method !== 'GET'
  if (changes) changing.now++
  try {
    res = await fetch('/api/v1' + path, {
      method, credentials: 'same-origin',
      ...(body !== undefined && { body: form ? body : JSON.stringify(body) }),
      ...(body !== undefined && !form && { headers: { 'Content-Type': 'application/json' } }), keepalive: last, ...(stop && { signal: stop }),
    })
  } catch {
    throw new Unreachable()
  } finally {
    if (changes) { changing.now--; changing.ended++ }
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
