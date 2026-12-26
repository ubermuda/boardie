// @vitest-environment jsdom
import { beforeEach, expect, it } from 'vitest'
import { anyKept, forget, keep, keepDescription, kept, keptDescription } from './drafts'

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
