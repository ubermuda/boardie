// Small extras for a time of the year. One setting in Appearance turns all of them off.
import { signal } from '@preact/signals'

export const seasonal = signal(localStorage.getItem('seasonal') !== 'n')
export const snowing = signal(false)

/**
 * Whether the device is in the southern half of the world, by its time zone. Clocks are
 * further ahead in summer. These are the southern ones that never change them, without
 * the tropics, which have no such seasons.
 */
export const south = (zone = Intl.DateTimeFormat().resolvedOptions().timeZone, year = new Date().getFullYear()) =>
  new Date(year, 0).getTimezoneOffset() < new Date(year, 6).getTimezoneOffset() ||
  /Argentina|Buenos|Montevideo|Asuncion|Sao_P|Punta|Austr|Johannes|Maputo|Harare|Windh/.test(zone)

/** 0 is winter, then spring, summer, and autumn. */
export const season = (month = new Date().getMonth(), below = south()) => Math.floor((month + (below ? 7 : 1)) % 12 / 3)

export function setSeasonal(on: boolean) {
  seasonal.value = on
  if (!on) snowing.value = false
  localStorage.setItem('seasonal', on ? '' : 'n')
}
export function toggleSnow() {
  snowing.value = !snowing.value
  if (snowing.value) import('./rest').then((m) => m.snow(), () => { snowing.value = false })
}
