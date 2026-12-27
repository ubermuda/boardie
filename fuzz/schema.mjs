/** Says what doesn't fit a schema of the API description, or nothing. Only the parts of JSON Schema that it uses. */
export function check(schema, v, all, at = 'answer') {
  if (schema.$ref) return check(all[schema.$ref.split('/').pop()], v, all, at)
  const types = [schema.type].flat().filter(Boolean)
  const is = v === null ? 'null' : Array.isArray(v) ? 'array' : typeof v
  if (types.length && !types.includes(is) && !(is === 'number' && (types.includes('integer') && Number.isInteger(v)))) return `${at} is ${is}, not ${types}`
  if (schema.enum && !schema.enum.includes(v)) return `${at} is ${JSON.stringify(v)}, not one of ${schema.enum}`
  if (is === 'array') {
    for (const [i, x] of v.entries()) { const p = check(schema.items ?? {}, x, all, `${at}[${i}]`); if (p) return p }
  }
  if (is === 'object') {
    for (const k of schema.required ?? []) if (!(k in v)) return `${at} has no ${k}`
    for (const [k, x] of Object.entries(v)) {
      const s = schema.properties?.[k] ?? (typeof schema.additionalProperties === 'object' ? schema.additionalProperties : undefined)
      if (!s && schema.additionalProperties === false) return `${at} has ${k}, which isn’t described`
      const p = s && check(s, x, all, `${at}.${k}`)
      if (p) return p
    }
  }
}
