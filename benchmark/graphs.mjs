// Draws the graphs of docs/benchmarks.md, one for light and one for dark pages.
import { mkdirSync, writeFileSync } from 'node:fs'

const out = '../docs/images/benchmarks'
const looks = {
  light: { page: '#ffffff', ink: '#1f2328', soft: '#59636e', boardie: '#5370ac', other: '#a3abb8', line: '#d1d9e0' },
  dark: { page: '#0d1117', ink: '#f0f6fc', soft: '#9198a1', boardie: '#8fa8dc', other: '#565e6c', line: '#3d444d' },
}
const width = 500, left = 180, right = 62, bar = 14, step = 25, head = 38, pad = 16
const escape = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;')

// Each graph has its own background. GitHub's theme can differ from the system's, and then the
// page shows the graph for the other one: without a background, its text can't be read.
/** A row of bars for each part, the smallest first. A part is { title, rows: [{ name, label, value, text }] }. */
export function graph(file, parts) {
  mkdirSync(out, { recursive: true })
  for (const [mode, c] of Object.entries(looks)) {
    let y = 0, body = ''
    for (const { title, rows } of parts) {
      const most = Math.max(...rows.map((r) => r.value)), from = y + head
      body += `<text x="0" y="${y + 18}" class="title">${escape(title)}</text>\n`
      y = from
      for (const { name, label, value, text } of [...rows].sort((a, b) => a.value - b.value)) {
        const w = Math.max(2, value / most * (width - left - right)), r = Math.min(4, w / 2), us = name.startsWith('boardie')
        body += `<text x="${left - 10}" y="${y + bar - 2}" class="name${us ? ' us' : ''}">${escape(label)}</text>`
          + `<path d="M${left} ${y}h${(w - r).toFixed(1)}a${r} ${r} 0 0 1 ${r} ${r}v${bar - 2 * r}a${r} ${r} 0 0 1 -${r} ${r}h-${(w - r).toFixed(1)}z" fill="${us ? c.boardie : c.other}"/>`
          + `<text x="${(left + w + 7).toFixed(1)}" y="${y + bar - 2}" class="${us ? 'us' : ''}">${escape(text)}</text>\n`
        y += step
      }
      body += `<path d="M${left - .5} ${from - 5}V${y - step + bar + 5}" stroke="${c.line}"/>\n`
      y += 12
    }
    const height = y - 18
    writeFileSync(`${out}/${file}-${mode}.svg`, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${-pad} ${-pad} ${width + 2 * pad} ${height + 2 * pad}" width="${width + 2 * pad}" height="${height + 2 * pad}">
<style>text { font: 13px -apple-system, "Segoe UI", "Noto Sans", Helvetica, Arial, sans-serif; fill: ${c.soft} } .title { font-size: 14px; font-weight: 600; fill: ${c.ink} } .name { text-anchor: end } .us { font-weight: 600; fill: ${c.ink} }</style>
<rect x="${.5 - pad}" y="${.5 - pad}" width="${width + 2 * pad - 1}" height="${height + 2 * pad - 1}" rx="6" fill="${c.page}" stroke="${c.line}"/>
${body}</svg>
`)
  }
}
