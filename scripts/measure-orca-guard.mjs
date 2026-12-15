// macOS isolated host. Both modes exercise the same production worker and
// identical synthetic launches. No real account, terminal, or Orca access.
import { execFileSync } from 'node:child_process'
import { mkdtemp, realpath, mkdir, readFile, writeFile, rename, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import assert from 'node:assert/strict'

function memory() {
  const text = execFileSync('footprint', ['-p', String(process.pid)], {encoding:'utf8'})
  const [, size, unit] = /Footprint:\s+([\d.]+)\s+([KMGT]?B)\b/.exec(text)
  return Number(size) * 1024 ** (['B','KB','MB','GB','TB'].indexOf(unit)-2)
}
const median = a => a.sort((x,y)=>x-y)[Math.floor(a.length/2)]
const root = await realpath(await mkdtemp(join(tmpdir(),'dash-worker-')))
process.env.HOME = root
const folder = join(root, 'Library/Application Support/DashIsland/OrcaBridge')
async function until(predicate) {
  for (let i=0; i<1000; i++) {
    const value = await predicate()
    if (value) return value
    await sleep(2)
  }
  throw Error('Worker timeout')
}
try {
  await mkdir(folder,{recursive:true,mode:0o700})
  const base = memory()
  const { default: activate } = await import('../integrations/orca-guard/main.mjs')
  let launch, status, nonce
  activate({host:{call:async (_, value)=>{status=value}},commands:{register(){}},
    hooks:{on:(_,handler)=>{launch=handler}}})
  async function request(agent) {
    nonce = await until(async ()=>{
      const data = JSON.parse(await readFile(join(folder,'request.json'),'utf8').catch(()=>'{}'))
      return data.agent===agent && data.nonce!==nonce && data.nonce
    })
  }
  await request('all')
  const elapsed=[], dispatch=[]
  const cpu = process.cpuUsage()
  for (let i=0;i<24;i++) {
    const agent = i%4===0?'claude':'codex'
    const event = {agent}
    const start = performance.now()
    assert.equal(launch(event,x=>x),event)
    dispatch.push(performance.now()-start)
    await request(agent)
    const text = 'Example '+i
    await writeFile(join(folder,'temp'),JSON.stringify({nonce,version:1,until:Date.now()+5000,
      text,tooltip:'Demo',tone:'warning'}))
    await rename(join(folder,'temp'), join(folder,'summary.json'))
    await until(()=>status?.text===text)
    assert.equal(status.icon,'warning')
    elapsed.push(performance.now()-start)
  }
  const cost=process.cpuUsage(cpu)
  await sleep(500)
  const idle=median([memory(),memory(),memory()])
  console.log(JSON.stringify({mode:process.execArgv,baseMiB:base,idleMiB:idle,
    warnings:elapsed.length,cpuMs:(cost.system+cost.user)/1000,
    hookMedianMs:median(dispatch),roundTripMedianMs:median(elapsed)}))
} finally {
  await rm(root,{force:true,recursive:true})
}
process.exit(0)
