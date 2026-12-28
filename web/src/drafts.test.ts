// @vitest-environment jsdom
import { beforeEach, expect, it } from 'vitest'
import { anyKept, belong, forget, keep, keepDescription, kept, keptDescription, settle } from './drafts'

beforeEach(() => localStorage.clear())

it('keeps text for each card until it is empty', () => {
  keep('c1', 'Half a comm')
  keep('c2', ' ')
  expect([kept('c1'), kept('c2')]).toEqual(['Half a comm', ''])
  keep('c1', '')
  expect(localStorage).toHaveLength(0)
})

it('keeps a changed description with the one it started from', () => {
  keepDescription('1', 'New', 'Old')
  expect(keptDescription('1', 'Changed by an agent')).toEqual(['New', 'Old'])
  keepDescription('1', '', 'Old') // emptied, which is a change too
  expect(keptDescription('1', 'Old')).toEqual(['', 'Old'])
  keepDescription('1', 'Old', 'Old')
  expect(keptDescription('1', 'Old')).toBeUndefined()
})

it('keeps them for whoever wrote them, and for nobody else', () => {
  keep('c1', 'A') // from before it was known whose they are
  belong('ann')
  belong('ann')
  expect(kept('c1')).toBe('A')
  belong('bob')
  expect(anyKept()).toBe(false)
})

it('forgets all of them, and nothing else', () => {
  localStorage.setItem('theme', 'dark')
  keep('c1', 'A')
  keepDescription('1', 'New', 'Old')
  expect(anyKept()).toBe(true)
  forget()
  expect(anyKept()).toBe(false)
  expect(localStorage.getItem('theme')).toBe('dark')
})

it('forgets a description that was saved after all', () => {
  keepDescription('1', 'New', 'Old')
  expect(keptDescription('1', 'New')).toBeUndefined()
  expect(localStorage).toHaveLength(0)
})

it('keeps a text until the server has it', async () => {
  let done = (_ok: boolean) => {}, back = ''
  const save = (text: string) => { keep('c1', text); settle('c1', new Promise<boolean>((go) => { done = go }), () => { back = text }) }, end = async (ok: boolean) => { done(ok); await Promise.resolve(); await Promise.resolve() }
  save('Sent')
  expect(kept('c1')).toBe('Sent')
  await end(true)
  expect(kept('c1')).toBe('')
  save('Refused')
  await end(false)
  expect([kept('c1'), back]).toEqual(['Refused', 'Refused'])
  save('Refused too')
  keep('c1', 'Newer')
  await end(false)
  expect([kept('c1'), back]).toEqual(['Newer', 'Refused'])
})
