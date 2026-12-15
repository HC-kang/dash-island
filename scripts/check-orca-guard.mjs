// Exercise the worker in an isolated home. No Orca commands or real launches.
import assert from 'node:assert/strict'
import { mkdtemp, realpath, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'

const root = await realpath(await mkdtemp(join(tmpdir(), 'island-orca-')))
process.env.HOME = root
const folder = join(root, 'Library/Application Support/DashIsland/OrcaBridge')
const request = join(folder, 'request.json')
const result = join(folder, 'summary.json')
const deadline = async predicate => {
  for (let index = 0; index < 120; index++) {
    if (await predicate()) return
    await wait(25)
  }
  assert.fail('Event timed out')
}
try {
  await mkdir(folder, { recursive: true, mode: 0o700 })
  const { default: activate, display } = await import('../integrations/orca-guard/main.mjs')
  const now = Date.now()
  const example = {version: 1, tone: 'accent', text: 'Codex / Studio', tooltip: 'Example', until: now + 1200 }
  assert.equal(display(example, now).icon, 'gauge')
  for (const extra of [{until: now}, {until: now + 301000}, {version: 2}, {text: 'x\ny'}, {tone: 'wrong'}, {text:'x'.repeat(65)}]) {
    assert.equal(display({...example, ...extra}, now).text, 'Dash Island')
  }
  const events = []
  let hook, command
  activate({
    host: { call: async (method, value) => events.push({method,value}) },
    hooks: { on: (name, handler) => { assert.equal(name,'agent.launch.before'); hook = handler } },
    commands: { register: (_, run) => { command = run } }
  })
  const hint = async () => JSON.parse(await readFile(request, 'utf8').catch(()=>'{}'))
  await deadline(async () => (await hint()).agent === 'all' && events.length > 0)
  for (const agent of ['claude', 'codex']) {
    const original = Object.freeze({ agent, get command() { throw Error() }, get env() { throw Error() } })
    const passed = hook(original, value => value)
    assert.equal(passed, original)
    await deadline(async () => (await hint()).agent === agent)
    assert.deepEqual(Object.keys(await hint()).sort(), ['agent','at','nonce'])
  }
  // A cancelled request can still reply after a later launch. A different
  // nonce must never display a leftover account even for the same provider.
  const abandoned = await hint()
  for (const agent of ['codex', 'claude', 'codex']) {
    const event = Object.freeze({agent})
    assert.equal(hook(event, x => x), event)
  }
  await deadline(async () => {
    const next = await hint()
    return next.agent === 'codex' && next.nonce !== abandoned.nonce
  })
  const sent = events.length
  await writeFile(result + '.temp', JSON.stringify({...example, text:'Abandoned', nonce:abandoned.nonce, until:Date.now()+3000}))
  await rename(result + '.temp',result)
  await deadline(() => events.length > sent)
  assert(!events.some(({value}) => value.text === 'Abandoned'))
  await command()
  assert.equal((await hint()).agent, 'all')
  const marker = events.length
  await writeFile(result, JSON.stringify({...example, nonce:'previous', until:Date.now()+1000}))
  await deadline(() => events.length > marker)
  assert.equal(events.at(-1).value.text, 'Dash Island')
  await writeFile(result + '.temp', JSON.stringify({...example, nonce:(await hint()).nonce, until:Date.now()+1000, tone:'warning'}))
  await rename(result + '.temp',result)
  await deadline(() => events.at(-1)?.value.icon === 'warning')
  await deadline(() => events.at(-1)?.value.text === 'Dash Island')
  assert(events.every(({method})=>method==='statusBar.update'))
  console.log('Launch unchanged, hints minimized, status rendered, expiry cleared.')
} finally {
  await rm(root, { recursive:true, force:true })
}
process.exit(0)
