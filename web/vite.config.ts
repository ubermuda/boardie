import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
// @ts-expect-error It has no types.
import subset from 'subset-font'
import type { Plugin } from 'vite'
import { defineConfig } from 'vitest/config'

const here = (path: string) => fileURLToPath(new URL(path, import.meta.url))

/** Leaves out what a dependency or Vite itself adds and nothing here uses. */
const lighter: Plugin = {
  name: 'lighter',
  transform(code, id) {
    // It loads what a later file needs along with it. The server's page already names those files.
    if (id.includes('vite/preload-helper')) return 'export const __vitePreload = (load) => load()'
    if (id.includes('marked.esm')) {
      // The choices that markdown.tsx makes, so that what the others need can go.
      const fixed = Object.entries({ pedantic: false, silent: false, gfm: true, breaks: true, extensions: null, hooks: null })
      let less = fixed.reduce((all, [name, value]) => all.replaceAll('this.options.' + name, String(value)), code).replace(/,pedantic:\w+(?=\})/g, '')
        // Whether a pattern can look behind, which every browser does that knows light-dark() in style.css.
        .replace(/\(\(\w=""\)=>\{try\{return!!new RegExp\("\(\?<=1[^{}]*\}catch\{return!1\}\}\)\(\)/, 'true')
        // markdown.tsx only replaces how tables are read. The rest are the tokenizer's own.
        .replace(/this\.tokenizer\.(?!table\b)(\w+)===\w+\.prototype\.\1(?!\w)/g, 'true')
        .replace(/\{pedantic:(\w+),gfm:(\w+)\}=this\.options/g, '$1=false,$2=true')
        // markdown.tsx always passes its own.
        .replace(/(this\.options=\w)\|\|\w+(?=[,}])/g, '$1')
      // Of its sets of rules, only those for these choices are ever used.
      for (const [what, by] of [
        [/\{normal:\w+,gfm:(\w+)\}/, '{gfm:$1}'], [/\{normal:\w+,gfm:\w+,breaks:(\w+)\}/, '{breaks:$1}'],
        [/(block:\w+)\.normal\b/, '$1.gfm'], [/(inline:\w+)\.normal\b/, '$1.breaks'], [/\.normal(?=\.tag\b)/, '.breaks'], [/\.normal(?=\.autolink\b)/, '.breaks'],
        [/\{if\((\w)\.url===\w+\.url\)\{if\(\1\.text===\w+\.text\)return \w+;if\(\1\.text===\w+\.text\)return (\w+)\}\}/, '{return $2}'],
      ] as const) {
        if (!what.test(less)) throw new Error('marked no longer picks its rules as it did. Look at what vite.config.ts leaves out.')
        less = less.replace(what, by)
      }
      // What puts the parts together for any options, and an instance of that. markdown.tsx uses the parts.
      const name = (part: string) => new RegExp(`(\\w+) as ${part}\\b`).exec(code)?.[1], end = less.indexOf(`var ${name('Marked')}=class`)
      if (code.length - less.length < 400 || end < 0) throw new Error('marked is no longer built as it was. Look at what vite.config.ts leaves out.')
      less = less.slice(0, end) + `export{${['Lexer', 'Parser', 'Renderer'].map((n) => `${name(n)} as ${n}`)}}`
      // The long way to say renderer[type](token), and how it writes pictures, which markdown.tsx replaces.
      for (const [what, by] of [
        [/switch\((\w)\.type\)\{case"space":\{(\w)\+=([\w.]+)\..*?throw new Error\(\w\)\}\}/s, '$2+=$3[$1.type]($1)'],
        [/switch\((\w)\.type\)\{case"escape":\{(\w)\+=([\w.]+)\..*?throw new Error\(\w\)\}\}/s, '$2+=$3[$1.type==="escape"?"text":$1.type]($1)'],
        [/image\(\{href:[^]*?,\w\}(?=text\()/, ''],
        // The language of a piece of code, which markdown.tsx leaves out.
        [/(?<=let )\w=\(\w\|\|""\)\.trim\(\)\.match\([^)]*\)\?\.\[0\],/, ''],
        [/\w\?'<pre><code class="language-'[^]*?:(?="<pre>)/, ''],
        // What markdown.tsx doesn't call.
        [/static get rules\(\)\{return\{[^}]*\}\}/, ''],
        [/static lexInline\([^]*?\.inlineTokens\(\w\)\}/, ''],
        [/static parseInline\([^}]*\}/, ''],
        [/,this\.textRenderer=new \w+,this\.textRenderer\.parser=this/, ''],
      ] as const) {
        if (!what.test(less)) throw new Error('marked no longer writes HTML as it did. Look at what vite.config.ts shortens.')
        less = less.replace(what, by)
      }
      const key = (p: { type: string; key?: unknown }) => p.type === 'Property' ? (p.key as { name?: string }).name : undefined
      // Patterns that nothing refers to any more, also those in a list of them. The build can't tell that making one does nothing else.
      for (let before = 0; before !== less.length;) {
        before = less.length
        const all = this.parse(less).body.flatMap((line) => line.type === 'VariableDeclaration' ? line.declarations : [])
        const once = (name: string, dot = '') => less.match(new RegExp(`(?<![\\w$]${dot})${name.replace('$', '\\$')}(?![\\w$])`, 'g'))?.length === 1
        const gone = all.filter(({ id, init }) => id.type === 'Identifier' && init && 'end' in init && once(id.name, '|(?<!\\.\\.)\\.'))
        for (const { init } of gone.reverse()) less = less.slice(0, init!.start) + '0' + less.slice(init!.end)
        if (before !== less.length) continue
        const parts = all.flatMap(({ init }) => init?.type === 'ObjectExpression' ? init.properties : []).filter((p) => p.type === 'Property' && p.key.type === 'Identifier' && (/^pedantic./.test(p.key.name) || once(p.key.name)))
        // And those in rules that are only there to be added to, and replaced there.
        for (const { id, init } of all) {
          if (id.type !== 'Identifier' || init?.type !== 'ObjectExpression') continue
          const by = all.flatMap(({ init }) => init?.type === 'ObjectExpression' && init.properties[0]?.type === 'SpreadElement' && init.properties[0].argument.type === 'Identifier' && init.properties[0].argument.name === id.name ? [init.properties.map(key)] : [])
          if (by.length && less.match(new RegExp(`(?<![\\w$])${id.name.replace('$', '\\$')}(?![\\w$])`, 'g'))?.length === by.length + 1) parts.push(...init.properties.filter((p) => key(p) && by.every((keys) => keys.includes(key(p)))))
        }
        for (const { start, end } of [...new Set(parts)].sort((a, b) => b.start - a.start)) less = less.slice(0, start) + less.slice(end).replace(/^,/, '')
      }
      // Short names for what only its own parts read from each other, such as blockquoteListItemStart. Nothing outside uses one with a capital.
      const own = ['lastIndex', ...[String, RegExp, Array, Number, Object, WeakMap].flatMap((x) => [x, x.prototype].flatMap((y) => Object.getOwnPropertyNames(y)))]
      const names = [...new Set([...less.matchAll(/\.([a-z]+[A-Z]\w*)/g)].map((m) => m[1]!))].filter((n) => !own.includes(n))
      if (names.length < 80 || /\bp\d+_\b/.test(less)) throw new Error('marked names its parts in another way. Look at what vite.config.ts shortens.')
      less = less.replace(/(?<![\w$])[a-z]\w*(?![\w$])/gi, (word) => names.includes(word) ? `p${names.indexOf(word)}_` : word)
      return { code: less, map: null }
    }
  },
  generateBundle: {
    order: 'post',
    handler(_, bundle) {
      const parts = Object.values(bundle).filter((p) => p.type === 'chunk')
      // The list of files that Vite's helper would load, which the one above doesn't look at.
      for (const part of parts) part.code = part.code.replace(/^const __vite__mapDeps=.*?i=>d\[i\]\);\s*/, '').replace(/,__vite__mapDeps\(\[[\d,]*\]\)/g, '')
      // The first file gives about 200 things to the others. Those that rest.ts uses get the names that they have
      // there, or that would be a list of 200 pairs of random letters, which doesn't compress.
      const first = parts.find((p) => p.isEntry)!, rest = parts.find((p) => p.name === 'rest')!
      const pairs = (list: string) => list.split(',').map((x) => { const [from, to = from] = x.split(' as '); return [from!, to!] as const })
      const uses = new RegExp(`(?<=import\\{)[^}]+(?=\\}from\\s*["'\`]\\./${first.fileName.split('/').pop()!.replace(/[.$]/g, '\\$&')})`), gives = /(?<=export\{)[^}]+(?=\};?\s*$)/
      const names = new Map(pairs(uses.exec(rest.code)?.[0] ?? '')), all = pairs(gives.exec(first.code)?.[0] ?? '')
      if (names.size < 100 || all.length < names.size) throw new Error('The files are no longer built as they were. Look at what vite.config.ts renames.')
      const taken = new Set(names.values())
      for (const [, name] of all) if (!names.has(name)) { let n = 0; while (taken.has('a' + n)) n++; names.set(name, 'a' + n); taken.add('a' + n) }
      const say = (from: string, to: string) => from === to ? from : `${from} as ${to}`
      first.code = first.code.replace(gives, (list) => { const own = new Map(pairs(list).map(([x, name]) => [name, x])); return [...names].map(([name, to]) => say(own.get(name)!, to)).join() })
      for (const part of parts) part.code = part.code.replace(uses, (list) => pairs(list).map(([name, own]) => say(names.get(name)!, own)).join())
      // Short names for what the styles use to tell light from dark.
      for (const part of Object.values(bundle)) {
        const short = (text: string) => text.replace(/--lightningcss-(l|d)(ight|ark)/g, '--$1')
        if (part.type === 'chunk') part.code = short(part.code)
        else if (/\.(css|html)$/.test(part.fileName)) part.source = short(String(part.source))
      }
    },
  },
}

/** Puts the styles after what index.html shows by itself. In the head, the browser would show nothing before they are there. */
const shell: Plugin = {
  name: 'shell',
  transformIndexHtml: {
    order: 'post',
    handler(html) {
      const link = /\s*<link rel="stylesheet"[^>]*>/.exec(html)?.[0]
      if (link) html = html.replace(link, '').replace('<!--styles-->', link.trim())
      return html.replace(/<!-- [^]*?-->\n/g, '')
    },
  },
}

/** The font without what nothing here uses: the digits for fractions, the heaviest weights,
 *  letters that style.css has the browser take from another file, and where accents go on
 *  letters that have no form with one. Browsers place those themselves. Nor the forms for Turkish,
 *  Romanian, and Catalan, which only show on a page in that language, and this one is in English. */
const font: Plugin = {
  name: 'font',
  async buildStart() {
    const name = 'figtree-latin-wght-normal.woff2'
    const range = /unicode-range: ([^}]*)/.exec(readFileSync(here('src/style.css'), 'utf8'))![1]!
    const every = range.match(/[\dA-F]+(-[\dA-F]+)?/g)!.map((r) => {
      const [from, to = from] = r.split('-').map((x) => parseInt(x, 16))
      return String.fromCodePoint(...Array.from({ length: to! - from! + 1 }, (_, i) => from! + i))
    }).join('')
    writeFileSync(here('node_modules/' + name), await subset(readFileSync(here('node_modules/@fontsource-variable/figtree/files/' + name)), every, { targetFormat: 'woff2', keepFeatures: ['rvrn', 'kern', 'tnum'], variationAxes: { wght: { min: 300, max: 800 } } }))
  },
}

/** The bird of the README that sings, without its square, and light and dark in one file. */
const bird: Plugin = {
  name: 'bird',
  buildStart() {
    const [light, dark] = ['bird', 'bird-dark'].map((n) => readFileSync(here(`../docs/images/${n}.svg`), 'utf8').replace(/<rect.*\n/, ''))
    const [from, to] = [light!, dark!].map((s) => [...s.matchAll(/ fill="(#\w+)"/g)].map((m) => m[1]))
    const colors = new Set(from!.map((c, i) => `[fill="${c}"]{fill:${to![i]}}`))
    writeFileSync(here('node_modules/bird.svg'), light!.replace('</style>', `@media(prefers-color-scheme:dark){${[...colors].join('')}}</style>`))
  },
}

// The Go server embeds the result.
export default defineConfig({
  plugins: [lighter, shell, font, bird],
  // The tests use it as it is shipped.
  test: { server: { deps: { inline: ['marked'] } } },
  build: { outDir: '../internal/web/dist', emptyOutDir: true, target: 'es2023', assetsInlineLimit: 0, modulePreload: false },
  // The font is next to the styles, also when both come from another address (BOARDIE_ASSETS_URL).
  experimental: { renderBuiltUrl: (_, { hostType }) => hostType === 'css' ? { relative: true } : undefined },
  server: { proxy: { '^/(api|auth|oauth|mcp|files|\\.well-known)(/|$)': { target: process.env.BOARDIE_SERVER ?? 'http://127.0.0.1:8090', changeOrigin: false } } },
})
