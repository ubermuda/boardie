// @vitest-environment jsdom
import { h, render } from 'preact'
import { act } from 'preact/test-utils'
import { expect, test } from 'vitest'
import { useLeave } from './ui'

test('a form that is not there yet is closed when it is left later', async () => {
  let closed = 0
  const Form = ({ shown }: { shown: boolean }) => {
    const ref = useLeave<HTMLFormElement>(() => { closed++ }, undefined, shown)
    return shown ? h('form', { ref }, h('input', {})) : null
  }
  document.body.innerHTML = '<div></div>'
  const at = document.body.firstElementChild!
  act(() => render(h(Form, { shown: false }), at))
  act(() => render(h(Form, { shown: true }), at))
  dispatchEvent(new Event('pointerdown'))
  dispatchEvent(new Event('pointerup'))
  await new Promise((done) => setTimeout(done, 5))
  expect(closed).toBe(1)
})
