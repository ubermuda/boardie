/** Codes such as HOME are 2 to 10 letters and digits, and start with a letter. */
export const goodCode = (code: string) => /^[A-Z][A-Z0-9]{1,9}$/i.test(code.trim())

/** The number in the code of a card: 42 of HOME-42. */
export const numberOf = (code: string) => code.slice(code.lastIndexOf('-') + 1)

/**
 * Suggests a code for a new board: the first letter of each word, or all of one
 * short word. The server does the same when none is given, in
 * internal/boards/codes.go, and it has the last word.
 */
export function suggestCode(name: string, used: string[]): string {
  const words = name.normalize('NFD').replace(/[\p{M}'’]/gu, '').toUpperCase().split(/[^A-Z0-9]+/).filter(Boolean)
  while (words[0] && words[0] < 'A') words.shift()
  let code = words.length === 1 ? words[0]!.length <= 7 ? words[0]! : words[0]!.slice(0, 4) : words.slice(0, 5).map((w) => w[0]).join('')
  if (code.length < 2) code = 'BOARD'
  for (let n = 2, c = code; ; n++) {
    if (!used.includes(c)) return c
    c = code.slice(0, 10 - String(n).length) + n
  }
}
