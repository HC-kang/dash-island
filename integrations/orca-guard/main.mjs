import { watch } from 'node:fs'
import { lstat, readFile, realpath, rename, writeFile, unlink } from 'node:fs/promises'
import { randomUUID } from 'node:crypto'
import { homedir } from 'node:os'
import { join } from 'node:path'

const directory = join(homedir(), 'Library/Application Support/DashIsland/OrcaBridge')
const fallback = { text: 'Dash Island', tooltip: 'Open Dash Island, then click to check local accounts.', tone: 'neutral', icon: 'gauge' }

export function display(data, now) {
  if (data?.version !== 1 || !Number.isFinite(data.until) || data.until <= now || data.until > now + 300000 ||
      !['accent', 'warning', 'neutral'].includes(data.tone) ||
      typeof data.text !== 'string' || typeof data.tooltip !== 'string' ||
      !data.text.trim() || data.text.length > 64 || data.tooltip.length > 256 ||
      /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/.test(data.text + data.tooltip)) return fallback
  return { text: data.text, tooltip: data.tooltip, tone: data.tone, icon: data.tone === 'warning' ? 'warning' : 'gauge' }
}

export default function activate(orca) {
  let watcher, expires, nonce, latest = 0, queue = Promise.resolve()
  const set = item => orca.host.call('statusBar.update', { id: 'quota', ...item }).catch(() => {})
  async function load() {
    const ticket = ++latest
    const path = join(directory, 'summary.json')
    try {
      const stat = await lstat(path)
      if (!stat.isFile() || stat.size > 8192 || stat.uid !== process.getuid()) throw Error()
      const data = JSON.parse(await readFile(path, 'utf8'))
      if (ticket !== latest) return
      clearTimeout(expires)
      const item = nonce && data.nonce === nonce ? display(data, Date.now()) : fallback
      if (item !== fallback) expires = setTimeout(() => set(fallback), Math.max(0, data.until - Date.now()))
      await set(item)
    } catch {
      if (ticket === latest) await set(fallback)
    }
  }
  function check(agent) {
    // Serialize rapid launches. A previous account is not an answer to a new request.
    queue = queue.then(() => send(agent))
    return queue
  }
  async function send(agent) {
    ++latest
    clearTimeout(expires)
    nonce = randomUUID()
    void set(fallback)
    try {
      const stat = await lstat(directory)
      if (!stat.isDirectory() || stat.uid !== process.getuid() || (stat.mode & 0o077) ||
          await realpath(directory) !== directory) throw Error()
      if (!watcher) {
        watcher = watch(directory, (_, name) => { if (name === 'summary.json') void load() })
        watcher.on('error', () => { watcher?.close(); watcher = undefined; void set(fallback) })
      }
      const temp = join(directory, nonce)
      await writeFile(temp, JSON.stringify({ nonce, agent, at: Date.now() }), { flag: 'wx', mode: 0o600 })
      try { await rename(temp, join(directory, 'request.json')) }
      finally { await unlink(temp).catch(() => {}) }
      await load()
    } catch { await set(fallback) }
  }
  orca.commands.register('dash-check', () => check('all'))
  orca.hooks.on('agent.launch.before', (event, next) => {
    // Do not inspect commands or environment, block a launch, or change the agent.
    const agent = event.agent === 'claude-agent-teams' ? 'claude' : event.agent
    if (agent === 'claude' || agent === 'codex') setImmediate(() => { void check(agent) })
    return next(event)
  })
  void check('all')
}
