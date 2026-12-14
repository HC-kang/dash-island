"""Exercise the sandbox panel in a throwaway browser with no Orca connection."""
from pathlib import Path
import os
import subprocess
import tempfile

panel = Path(__file__).with_name("orca") / "panel/index.html"
chrome = os.getenv("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
stub = """
<style>
:root { --orca-background:#141618; --orca-foreground:#f2f3f6; --orca-border:#30353b;
        --orca-muted-foreground:#a5acb8; --orca-primary:#f4af5c; --orca-secondary:#30353b; }
</style>
<script>
const events = {}
const example = [
  {agent:'codex', state:'waiting', title:'검색 결과 검토', stateStartedAt:Date.now()-5000},
  {agent:'claude', state:'blocked', task:{title:'변경 승인'}, stateStartedAt:Date.now()-120000},
  {agent:'grok', state:'working', title:'문서 비교', stateStartedAt:Date.now()-20000},
  {agent:'antigravity', state:'done', title:'종료'}
]
let context = {workspaceId:'example',displayName:'예시 작업 공간'}
const orca = { on:(name, fn) => events[name] = fn, host:{
  async call(method, args) {
    if(method === 'workspace.readContext') return context
    if(method !== 'agents.list' || args.workspaceId !== context.workspaceId) throw Error()
    return {agents:example}
  }
}}
</script>
"""
checks = """
<script>
async function check() {
  const assert = ok => { if(!ok) throw Error() }
  await refresh()
  assert(find('#waiting strong').textContent === '2')
  assert(find('#waiting li span').textContent === '변경 승인')
  assert(find('#active strong').textContent === '1')
  assert(!main.innerText.includes('종료'))
  const old = context
  const slow = refresh()
  context = null
  events['workspace.changed']()
  await slow
  await refresh()
  assert(main.hidden && main.textContent.indexOf('승인') === -1)
  context = old
  const call = orca.host.call
  orca.host.call = async () => { throw Error('private') }
  await refresh()
  assert(main.hidden && !document.body.innerText.includes('private'))
  orca.host.call = call
  events['agent.status.changed']()
  setTimeout(() => {
    assert(!main.hidden && find('#active strong').textContent === '1')
    document.documentElement.dataset.result = 'passed'
  }, 300)
}
check()
</script>
"""
with tempfile.TemporaryDirectory() as directory:
    page = Path(directory)/"panel.html"
    page.write_text(panel.read_text().replace("<script>", stub+"<script>", 1).replace("</html>", checks+"</html>"))
    result = subprocess.run([chrome, "--headless", "--disable-background-networking", "--no-first-run",
                             "--disable-extensions", "--user-data-dir="+directory, "--virtual-time-budget=900",
                             "--window-size=380,400", "--dump-dom", page.as_uri()], timeout=20,
                            check=True, capture_output=True)
    if b'data-result="passed"' not in result.stdout:
        raise RuntimeError("Orca panel did not pass the simulated workspace checks")
    print("Orca panel OK (mock host)")
