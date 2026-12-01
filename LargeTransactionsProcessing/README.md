# Large Transactions Processing — Revenue Cloud Winter ’27 Test Package

Everything we used to test Revenue Cloud **Large Transaction Processing** (Large Deals): Summer ’26 as a baseline, then Winter ’27 with the Large Deal settings off and on, on quotes from 10 to 16,000 lines. It includes the re-sync automation and quote document set-up we built along the way, the scripts that load and time the tests, and every result.

Tested by Stratus Carta, October to November 2026, on Winter ’27 (release 264). These are our results as of late November 2026. Later patches or releases may behave differently.

## What we found

- **Large Deals on:** calculation, quote edit, Opportunity sync, Create Order and Document Generation all reach 15,000 lines.
- **Cloning fails** on Large Deal quotes at every size (E12 up to 1,000 lines, E6 from 1,100 to 3,000, E15 from 8,000). Line clone shows success but adds nothing.
- **Calculation locks the quote.** The spinner clears in about 2 s, but the quote shows “Processing your request” and is read-only until the calculation finishes: 8 s at 10 lines, 14 s at 1,000, 1 min at 8,000, 1 min 55 s at 15,000. Our re-sync flows don’t add to this lock (tested with them off and on, 30 Nov 2026).
- **Sync and orders finish in the background.** At 15,000 lines the sync shows done in 2 s but writes for 40 s, and Create Order shows in 12 s but takes 99 s. The quote stays editable meanwhile.
- **Quote documents:** only Document Generation (a Word template) printed every line, 15,000 lines in about 50 s. Create PDF is empty from 3,000 lines with no error (E4). Generate PDF Document saves only up to 500 lines (E23).
- **Above 15,000 lines:** Place Sales Transaction reports success, then rejects the extra lines in the background (E18).
- **Set-up needed for Large Deals:**
  - Set the Large Deal flag when the quote is created.
  - Load lines through Place Sales Transaction with FORCE pricing (directly inserted lines price at £0).
  - Use a pricing procedure with Advanced decision tables only.
  - Add Initiate Sync to the Quote page layout.
  - Add your own re-sync automation if quote changes should reach the Opportunity. Asynchronous Opportunity Sync doesn’t re-sync on its own, and any write after the last sync blocks Create Order (E16).

The E codes are our own reference codes. The full list is in the presentation, and the exact error text is in the results CSVs.

## Folders

| Folder | What’s in it |
|---|---|
| [1 Re-sync Package v7](1%20Re-sync%20Package%20v7) | SFDX project: the QuoteCleanResync Apex batch job and its test, two Quote flows, four Quote fields and a permission set that keep the Opportunity in sync after each calculation. Also the test-data loader and the **Document Generation** set-up (flow, Quote button, Word template, context attributes). See its `README.md` and `document-generation/README.md`. |
| [2 Org Settings](2%20Org%20Settings) | Metadata to turn the two Large Deal settings on (`turn_on`) or off (`turn_off`) in Revenue Settings. |
| [3 Test Data and Clean-up Apex](3%20Test%20Data%20and%20Clean-up%20Apex) | Check loaded test quotes, delete a test set (dry run by default), and older direct-insert loaders (Large Deals off only). |
| [4 Diagnostics and Measurement Apex](4%20Diagnostics%20and%20Measurement%20Apex) | Quote activity timeline, duplicate-product check, sync and system timing scripts. |
| [5 UI Test Harness](5%20UI%20Test%20Harness) | Python and Playwright scripts that drove Chrome for every timed step, plus the log-to-CSV parsers. See its `README.md`. |
| [6 Results](6%20Results) | Pass 1 (Large Deals off) and Pass 2 (Large Deals on) CSVs and logs, quote document evidence and sample PDFs, and the 26–30 Nov 2026 re-tests (calculation lock, sync and order lock, re-sync flows off vs on) with screenshots. |

## Get started

You need a Revenue Cloud org on Winter ’27 or later (try a sandbox first), the Salesforce CLI (`sf`), and Python 3 with Chrome for the UI harness.

1. **Log in:** `sf org login web --alias <alias> --instance-url https://<mydomain>.my.salesforce.com`
2. **Turn on the Large Deal settings:** from `2 Org Settings`, run `sf project deploy start --metadata-dir turn_on --target-org <alias>`.
3. **Deploy the re-sync automation (optional):** from `1 Re-sync Package v7`, run `sf project deploy start --manifest manifest/package.xml --target-org <alias>`. Then assign the Quote Re-sync Fields permission set and add Initiate Sync to the Quote page layout.
4. **Set up quote documents:** deploy `manifest/document_generation.xml`, then follow `1 Re-sync Package v7/document-generation/README.md`.
5. **Load test quotes:** set the Ids in the CONFIG block of `1 Re-sync Package v7/scripts/apex/create_large_quote_test_data_pst.apex`, then run `SF_ORG=<alias> scripts/shell/run_pst_loop.sh` from `1 Re-sync Package v7`.
6. **Run the timed tests:** see `5 UI Test Harness/README.md`. Set `SF_ORG`, `SF_DOMAIN` and `SF_LIGHTNING` to your own org.

The Apex scripts run as Execute Anonymous (`sf apex run --file <script> --target-org <alias>`). Each one has a CONFIG block at the top: set the Ids there first. The Ids, alias (`CommsCloudOrg`) and domain in the scripts and results are from our own demo org.

## Please note

- Limits are guidelines, not guarantees. They will vary with your product model, pricing set-up and customisations.
- The tests ran over ordinary Wi-Fi, so the UI times aren’t lab-accurate. They show what a remote user could see.
- The re-sync automation is an example, not a supported product. Test it in a sandbox before using it in production.
