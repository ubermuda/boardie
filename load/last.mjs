// scripts/reference.mjs extracted the binary shipped for this platform.
import { resolve } from 'node:path'
import releases from '../scripts/update-releases.json' with { type: 'json' }

export function buildRelease(release) {
  return {
    name: release === 'last' ? releases.latest.tag : release,
    program: resolve('.servers/bin/release-' + release),
  }
}
