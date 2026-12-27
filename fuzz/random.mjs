// Random values that are the same again for the same seed.
import { createHash } from 'node:crypto'

export class Random {
  constructor(...from) { this.a = createHash('sha256').update(from.join('/')).digest().readUInt32LE() }
  /** A number from 0 up to, and not including, n. */
  int(n) {
    let t = this.a += 0x6D2B79F5
    t = Math.imul(t ^ t >>> 15, t | 1)
    t ^= t + Math.imul(t ^ t >>> 7, t | 61)
    return Math.floor(((t ^ t >>> 14) >>> 0) / 4294967296 * n)
  }
  chance(percent) { return this.int(100) < percent }
  pick(all) { return all[this.int(all.length)] }
  /** One of [weight, value]. */
  weighted(all) {
    let n = this.int(all.reduce((sum, [w]) => sum + w, 0))
    return all.find(([w]) => (n -= w) < 0)[1]
  }
  list(most, make) { return Array.from({ length: this.int(most + 1) }, (_, i) => make(i)) }
  id() { return 'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () => this.int(16).toString(16)) }
}

const words = ['card', 'Naïve', 'ÉCOLE', 'straße', 'İstanbul', 'ΟΔΟΣ', '日本語', '한국어', 'שלום', 'مرحبا', 'e\u0301', 'ﬁne', 'ǅ', '👩‍👩‍👧', '🐦', '🇧🇪', 'a', 'I', '42', '007', "it's", 'rock’n’roll', 'x_y', '100%', 'and/or', 'null', 'undefined', 'NaN', '-1', 'true']
const odd = ['\0', '\x01', '\x1b[31m', '\x7f', '\x85', '\u00a0', '\u00ad', '\u200b', '\u200d', '\u202e', '\u2028', '\u2029', '\u3000', '\ufeff', '\uffff', '\ufffd', '\ud800', '\udc00', '\u{10ffff}', 'a' + '\u0301'.repeat(30), '\r', '\r\n', '\n', '\t', '\v', '\f', ' ', '  ']
const html = ['<b>', '</b>', '<script>alert(1)</script>', '</script>', '<!--', '-->', '<!--head-->', '</title>', '<img src=x onerror=alert(1)>', '<a href="javascript:alert(1)">', '&lt;', '&amp;', '&#106;', '&', '"', "'", '<', '>', '<svg/onload=alert(1)>', ']]>', '<plaintext>', '<iframe src=//example.com>', '<form><input name=childNodes>', '<template>', '<table><td>', '$1', '$&', '$$', '%s', '%00', '{{', '${x}', "' OR 1=1 --", ';', '\\', '\\u0000', '../..']
const marks = ['# ', '###### ', '- ', '* ', '+ ', '1. ', '999999999) ', '> ', '>>> ', '- [ ] ', '- [x] ', '**', '__', '*', '_', '~~', '`', '``', '```', '```js\n', '~~~', '---', '***', '\n\n', '\n', '\n    ', '\t', '| a | b |\n|---|:-:|\n| 1 | 2 |\n', '[', '](', ')', '![', '][', '[x]: ', '<', '>', '\\', '\\*', '|', '  \n', 'https://example.com/a_b_c?d=e&f=(g)', 'www.example.com', 'me@example.com']
export const addresses = ['https://example.com', 'http://127.0.0.1:1/x', 'http://localhost/', 'http://[::1]:9/', 'HTTPS://EXAMPLE.COM', 'javascript:alert(1)', 'JaVaScRiPt:alert(1)', 'java\nscript:alert(1)', '\tjavascript:alert(1)', ' javascript:alert(1)', 'javascript&colon;alert(1)', '&#106;avascript:alert(1)', 'javascript://example.com/%0aalert(1)', 'data:text/html,<script>alert(1)</script>', 'vbscript:x', 'view-source:https://a', 'blob:https://a/b', 'file:///etc/passwd', 'cursor://open', 'com.example.app:/x', 'com.example.app:x', '//example.com', '/\\example.com', '\\\\example.com', 'https:example.com', 'https:/example.com', 'https:///example.com', 'https://a@b.com', 'https://good.com\\@evil.com', 'https://good.com%2f@evil.com', 'http://localhost@evil.com', 'http://localhost.evil.com', 'http://127.1/', 'http://2130706433/', 'http://0x7f.1/', 'https://exa mple.com', 'https://例え.jp/', 'https://example.com:99999/', 'https://example.com#x', 'mailto:a@b.c', 'tel:123', '#x', '?x', '', '%', 'https://[', 'http://a:b:c']

const some = (r, sets, most) => r.list(most, () => r.pick(r.pick(sets))).join(r.pick(['', '', ' ', '\n']))

/** Text as people, agents, and attackers write it. */
export function text(r, long = false) {
  const t = r.weighted([
    [6, () => r.list(6, () => r.pick(words)).join(' ')],
    [4, () => some(r, [words, odd], 6)],
    [4, () => some(r, [words, html], 6)],
    [long ? 20 : 3, () => markdown(r)],
    [2, () => some(r, [words, odd, html, marks], 20)],
    [1, () => r.pick(words).repeat(r.pick([50, 100, 200, 499, 500, 501]))],
    [long ? 1 : 0, () => r.pick([...words, ...marks, ...html]).repeat(r.pick([1000, 5000, 20_000]))],
  ])()
  return r.chance(5) ? r.pick([' ', '\n', '\u00a0', '\u2003']) + t + r.pick([' ', '\n', '\u3000']) : t
}

export const markdown = (r) => r.list(8, () => r.weighted([
  [5, () => some(r, [marks, words], 10)],
  [2, () => some(r, [marks, html, odd], 8)],
  [3, () => `${r.pick(['', '!'])}[${some(r, [words, marks], 2)}](${r.chance(20) ? '<' : ''}${r.pick(addresses)}${r.pick(['', ' "title"', " 'x'", ' (y)'])}${r.pick([')', ')', ')', ''])}`],
  [1, () => r.pick(marks).repeat(r.pick([3, 30, 300]))],
])()).join(r.pick(['\n', '\n\n', ' ']))

const small = { string: (r) => text(r), integer: (r) => r.pick([0, 1, 2, 3, 5, 100, 1800, 9999, 10_000, -1, 2 ** 31, 2 ** 53, 1e19, 1.5]), number: (r) => r.int(100), boolean: (r) => r.chance(50) }
const anything = (r) => r.pick([null, true, 0, -1, 1.5, 1e300, '', 'x', [], [[]], {}, { id: 1 }, [null]])

/** Go takes a key in capitals for the same one, Zig doesn't: `both` leaves the last two out. */
export const strangeKeys = ['other', '', '__proto__x', 'ID', 'Name']

/** A value for a JSON schema. Most fit it, and `wrong` is how many in a hundred don't on purpose. */
export function fits(r, schema, { known, name = '', schemas = {}, wrong = 2 }) {
  const all = { known, schemas, wrong }
  if (r.chance(wrong)) return anything(r)
  if (schema.$ref) return fits(r, schemas[schema.$ref.split('/').pop()], { ...all, name })
  const given = known(name, schema)
  if (given !== undefined) return given
  if (schema.enum) return r.chance(3) ? text(r) : r.pick(schema.enum)
  const type = Array.isArray(schema.type) ? schema.type.find((t) => t !== 'null') : schema.type
  if (type === 'array') return r.list(r.chance(3) ? 120 : 4, () => fits(r, schema.items ?? {}, { ...all, name: name.replace(/s$/, '') }))
  if (type === 'object' || schema.properties) {
    const out = {}
    for (const [k, s] of Object.entries(schema.properties ?? {})) {
      if (r.chance(schema.required?.includes(k) ? 100 - wrong : 40)) out[k] = fits(r, s, { ...all, name: k })
    }
    if (r.chance(wrong)) out[r.pick(strangeKeys)] = anything(r)
    return out
  }
  return (small[type] ?? anything)(r)
}

/** Damages bytes: flips, cuts, repeats, and takes out some of them. */
export function damage(r, bytes, times = 1 + r.int(6)) {
  let b = Buffer.from(bytes)
  for (; times > 0 && b.length; times--) {
    const at = r.int(b.length), n = 1 + r.int(r.pick([1, 4, 40]))
    const part = b.subarray(at, at + n)
    b = r.weighted([
      [6, () => { b[at] = r.pick([0, 1, 0x7f, 0x80, 0xff, r.int(256), b[at] ^ 1 << r.int(8)]); return b }],
      [1, () => b.subarray(0, at)],
      [2, () => Buffer.concat([b.subarray(0, at), b.subarray(at + n)])],
      [2, () => Buffer.concat([b.subarray(0, at), part, part, b.subarray(at + n)])],
      [1, () => Buffer.concat([b.subarray(0, at), Buffer.from(r.list(8, () => r.int(256))), b.subarray(at)])],
    ])()
  }
  return b
}
