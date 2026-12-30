// The README shows two of the files in examples/. They have to stay the same, apart from the
// comment at the top of the file.
import fs from 'node:fs'
const readme = fs.readFileSync('README.md', 'utf8')
for (const name of ['sqlite', 'postgres']) {
  const file = `examples/${name}/compose.yaml`
  const body = fs.readFileSync(file, 'utf8').replace(/^(#.*\n)+/, '')
  if (!readme.includes('```yaml\n' + body + '```\n')) {
    console.error(`${file} and its copy in README.md are different. Change both.`)
    process.exitCode = 1
  }
}
