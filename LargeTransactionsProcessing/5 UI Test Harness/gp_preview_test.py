# Preview PDF test: time to first page, then scroll the preview until "Loading More Pages" stops; count line rows shown.
import json, subprocess, sys, time
from playwright.sync_api import sync_playwright
qid, n = sys.argv[1], sys.argv[2]; CAP = int(sys.argv[3]) if len(sys.argv) > 3 else 600
url = json.loads(subprocess.run(['sf','org','open','--url-only','--json','-o','CommsCloudOrg','--path',f'/lightning/r/Quote/{qid}/view'],capture_output=True,text=True).stdout)['result']['url']
T = time.time
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False); pg = b.new_page(viewport={'width':1600,'height':1000})
    pg.goto(url); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(5000)
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').first.click()
    pg.get_by_role('menuitem', name='Generate PDF Document').click()
    pg.get_by_role('button', name='Preview PDF').wait_for(timeout=120000); pg.wait_for_timeout(8000)
    t0 = T(); pg.get_by_role('button', name='Preview PDF').click()
    dlg = pg.locator('section[role=dialog]:visible, div[role=dialog]:visible').last
    first = None; last_rows = -1; stable = None
    while T() - t0 < CAP:
        fr = [f for f in pg.frames if f.name.startswith('ServiceDocumentPrintModeFrame')]
        try: rows = fr[-1].locator('body').inner_text().count('Simple Test One Time') if fr else 0
        except Exception: rows = last_rows
        txt = pg.locator('body').inner_text()
        if rows and first is None: first = T() - t0; print(f'first page {first:.2f}s', flush=True)
        loading = 'Loading More Pages' in txt
        # scroll every scrollable element in the dialog to the bottom to pull in more pages
        pg.mouse.move(800, 500); pg.mouse.wheel(0, 4000)
        if rows != last_rows: print(f'{T() - t0:7.1f}s rows {rows} loading {loading}', flush=True); last_rows = rows; stable = T()
        if not loading and rows and T() - stable > 10: break
        if T() - stable > 90: print('no new rows for 120 s'); break
        time.sleep(1)
    pg.screenshot(path=f'prev2_{n}.png')
    print(f'RESULT|{n}|first page {first}|rows shown {last_rows}|still loading {loading}|{T() - t0:.1f}s')
    b.close()
