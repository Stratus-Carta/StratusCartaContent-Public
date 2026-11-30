# UI Test Harness

Drives Chrome with Playwright to run the eight timed tests on a quote, exactly as a user would. It records the UI time (click to screen free, to 0.01 s) and the system time (click to last record written, from Salesforce's timestamps, whole seconds). It also waits for background jobs and re-syncs to finish between steps.

## Setup (once)

- macOS with Google Chrome, and the `sf` CLI logged in to the org (`sf org login web --alias CommsCloudOrg`).
- Python 3.9 or later:
  ```bash
  cd "5 UI Test Harness"
  python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
  ```
  The scripts use the installed Chrome (`channel='chrome'`), so no Playwright browser download is needed.

Settings you can override with environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `SF_ORG` | `CommsCloudOrg` | sf CLI org alias |
| `SF_DOMAIN` | `https://stratuscarta18.my.salesforce.com/` | Polled to wait out network drops |
| `SF_LIGHTNING` | `https://stratuscarta18.lightning.force.com` | Your org's Lightning domain, used to open each quote |
| `PY` | `.venv/bin/python` | Python to run the tests with |
| `CAP` / `EDIT_CAP` | 240 s / 300 s | Hard limit per step / for Quote Edit (the Pass 2 runs used 900 / 300) |

## Running

```bash
./run_quote.sh <quoteId> <lines> [steps...]
#   steps: load calc sync calcsync pdf clone edit order   (default: all eight, in that order)

./run_all.sh     # all eight steps on every quote in quotes.txt, one log per quote in logs/
./run_v7.sh      # Edit then Create Order only, on every quote in quotes.txt
```

- `quotes.txt`: one quote per line, `<quoteId> <lines>`, smallest first. It holds the Pass 2 quotes.
- Keep the Mac awake and online for the whole run (`caffeinate -i ./run_all.sh`). A sleep breaks the run; network drops are retried automatically.
- Large quotes take a while: all eight steps on 15,000 lines take about 15 minutes, mostly waiting for background jobs.

| Step | What it does | UI time ends when |
|---|---|---|
| load | Opens the quote | Lines shown |
| calc | Reprice All | Progress bar gone / message shown |
| sync | Initiate Sync | Message shown |
| calcsync | Reprice All on the synced quote | Progress bar gone / message shown |
| pdf | Create PDF (preview) | Preview shown (Save to Quote not timed) |
| clone | Deep Clone | Error or success message |
| edit | Select all (first page), Quantity +1, Save | "Quote … was updated" |
| order | Create Order → Create Single Order → Next | Wizard closed / order message |

## Quote document tests (12/11/2026)

Run on their own, after the eight steps, with the same Pass 1 or Pass 2 set-up (`2 Org Settings`).

```bash
PY=.venv/bin/python ./run_dg.sh quotes_pass2.txt logs/dg_pass2       # Document Generation on every quote in the list
.venv/bin/python dg_log_to_csv.py "Pass 2" quotes_pass2.txt logs/dg_pass2 Pass2_W27_Document_Generation_results.csv
.venv/bin/python gp_test.py <quoteId> <lines>                        # Generate PDF Document: preview, then Create PDF
.venv/bin/python gp_log_to_csv.py <run log> <out.csv> "Pass 2"
```

| Test | What it does | UI time ends when | System time ends when |
|---|---|---|---|
| Document Generation (`dg_test.py`) | More actions → Document Generation → Basic Quote Template (or `TEMPLATE=…`) → Next, then Finish (needs `1 Re-sync Package v7/document-generation` set up) | Document Requested screen shown. On 12/11/2026 the flow ran from a Quote page tab with no message (E26) | Document Generation Process Success and the PDF attached |
| Generate PDF Document (`gp_test.py`) | More actions → Generate PDF Document, then Create PDF | Document Editor preview shown | PDF saved to the quote (fails from 1,000 lines, E23) |
| Preview PDF (`gp_preview_test.py`) | Scrolls the preview to the end | Last page loaded | – |

Every saved PDF is downloaded and its product rows counted, so empty or partial documents are caught. `quotes_pass1.txt` and `quotes_pass2.txt` hold the Pass 1 and Pass 2 quotes.

## From logs to the results CSV

```bash
.venv/bin/python parse2.py results.csv logs/run_*.log logs/v7_*.log
```
Later logs replace earlier results for the same quote size and test. The Pass 2 CSV in `6 Results` was made with the first-run logs (sizes in order, then `run_8000_order.log`), then the v7 re-run logs. Rebuilt on 04/11/2026: an exact match.

## Files

| File | Purpose |
|---|---|
| `run_quote.sh` | Runs the steps on one quote, retries network failures, collects system timings |
| `run_tests.py` | load, calc, sync, calcsync steps |
| `pdf_test.py`, `clone_test.py`, `edit_test.py`, `order_test.py` | The other four steps |
| `wait_idle.py` + `idle.apex` | Waits until the quote has no running jobs, calculation or re-sync |
| `sysq.py` + `system_window.apex` | Records written for the quote between two times |
| `parse2.py` | Logs → results CSV (Pass 2 columns: adds background jobs and re-sync) |
| `dg_test.py`, `run_dg.sh`, `dg_log_to_csv.py` | Document Generation test, its runner and log → CSV parser |
| `gp_test.py`, `gp_preview_test.py`, `gp_log_to_csv.py` | Generate PDF Document test, Preview PDF test and log → CSV parser |
| `pass1/` | Pass 1 versions (Large Deals off: no background-job wait) and its parser. Copy them into this folder to run them. |

Temporary `_*.apex` files are written here while tests run; they can be deleted.
