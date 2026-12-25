import { expect, test } from 'vitest'
import { goodCode, numberOf, suggestCode } from './codes'

// The same names as in internal/boards/codes_test.go.
test('suggests what the server would', () => {
  const names = { 'Boardie': 'BOARDIE', 'Groceries': 'GROC', 'Home renovation': 'HR', 'Économie d’énergie': 'ED', "It's fine": 'IF', '2027 plans': 'PLANS', 'Plans 2027': 'P2', 'X': 'BOARD', 'Дом': 'BOARD', '': 'BOARD', 'a b c d e f g': 'ABCDE', 'R2-D2': 'RD', 'Test: long lists': 'TLL' }
  for (const [name, code] of Object.entries(names)) expect(suggestCode(name, []), name).toBe(code)
  expect(suggestCode('Boardie', ['BOARDIE', 'BOARDIE2'])).toBe('BOARDIE3')
})

test('knows a good code', () => {
  for (const c of ['AB', 'brdie', ' HOME ', 'A123456789']) expect(goodCode(c), c).toBe(true)
  for (const c of ['', 'A', '1A', 'A-B', 'ELEVENCHARS']) expect(goodCode(c), c).toBe(false)
})

test('reads the number of a card', () => {
  expect([numberOf('HOME-42'), numberOf('R2-7')]).toEqual(['42', '7'])
})
