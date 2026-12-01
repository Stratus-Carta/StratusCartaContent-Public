# Document Generation: quote documents to 15,000 lines

How to set up quote PDFs that print every quote line: 15,000 lines with Large Deals on, and 16,000 with them off (tested 12/11/2026, set-up updated 16/11/2026). It uses Revenue Cloud **Document Generation** (server side, Word template, Context Service tokens). A **Document Generation** button on the quote opens a screen flow, which requests the PDF.

Create PDF (classic quote template) is empty from 3,000 lines (E4), and Generate PDF Document (Document Builder) saves only to 500 lines (E23). This was the one document route that worked at every size.

## What's here

| Item | Where | How it gets into the org |
|---|---|---|
| Flow **Quote Document from Word Template** (screen flow) | `../force-app/main/default/flows/Quote_Document_from_Word_Template.flow-meta.xml` | Deploy (step 1) |
| Quote quick action **Document Generation** (opens the flow) | `../force-app/main/default/quickActions/Quote.Document_Generation.quickAction-meta.xml` | Deploy (step 1) |
| **Document Generation settings** (server-side generation on) | `../force-app/main/default/documentGenerationSettings/DocGen.documentGenerationSetting-meta.xml` | Deploy (step 1) |
| Context attributes **AccountName__c**, **AccountPhone__c**, **AccountWebsite__c** and their mappings | `reference/SalesTransactionContextExt_256_account_attributes.xml` | By hand (step 2) |
| Word template file | `Basic Quote Template.docx` | By hand (step 3) |
| Quote Record Page with the Document Generation button | `reference/Quote_Record_Page3.flexipage-meta.xml` | By hand (step 4) |

The context attributes, template and button are set up by hand. Deploying our whole context definition or Quote page would overwrite yours, so the reference files are there to compare against, not to deploy.

## Before you start

- Revenue Cloud with Document Generation. Users need the standard permission sets **DocGen User** and **DocGen Runtime User**; whoever builds templates also needs **DocGen Designer**. Everyone needs **Context Service Runtime**.
- Salesforce assigns **ServerSideDocGenC2CPermSet** to the **Platform Integration User** by itself the first time server-side generation runs (in our org on 12/11/2026). If requests stay In Progress, check it's there.
- Large Deals can be on or off. Document Generation worked the same either way.

## Set-up

### 1. Deploy the flow, button and settings

From this package's folder:

```bash
sf project deploy start --manifest manifest/document_generation.xml --target-org <alias>
```

- The settings turn on server-side document generation (Setup → Document Generation Settings), with the template library **Docgen Document Template Library**.
- The flow is deployed active. It lists every **active Microsoft Word** template, asks for one, then creates a **Document Generation Process** request for the quote.
- The PDF is named `Quote-<quote number>_YYYY-MM-DD_HHMM`. The time is GMT plus the flow constant **Time_Zone_Offset_Hours** (4, for Dubai). Change the constant in Flow Builder for another time zone.

### 2. Add the account details to the context definition

The template prints the account's name, phone and website, so the Sales Transaction context needs three extra attributes.

1. Setup → **Context Definitions** → your Sales Transaction extension (ours: **SalesTransactionContextExt_256**).
2. On the **SalesTransaction** node, add three attributes: **AccountName__c**, **AccountPhone__c** and **AccountWebsite__c** (each string, input/output). Give each a tag with the same name.
3. Open the **Map Data** tab, mapping **QuoteEntitiesMapping**, and map:

   | Attribute | Field path |
   |---|---|
   | AccountName__c | Quote → **Account** → Name |
   | AccountPhone__c | Quote → **Account** → Phone |
   | AccountWebsite__c | Quote → **Account** → Website |

   Map through **Account**, not **Quote Account**. Our test quotes have Quote Account empty, so mapping through it printed a blank name. Don't use the quote's own Phone field either.
4. Save, then publish or activate the mapping if your org asks.

### 3. Create the Word template

1. App Launcher → **Document Templates** (Document Template Designer) → **New** → **Microsoft Word**.
2. Fill in:

   | Field | Value |
   |---|---|
   | Name | Basic Quote Template |
   | Usage type | Revenue Lifecycle Management |
   | Document generation mechanism | Server Side |
   | Token mapping type / method | JSON / Context Service |
   | Context definition | your Sales Transaction extension (ours: SalesTransactionContextExt_256) |
   | Context mapping | QuoteEntitiesMapping |

3. Upload `Basic Quote Template.docx`, save, then **Activate**.

Tokens in the template:
- Header: `{{AccountName__c}}`, `{{AccountPhone__c}}`, `{{AccountWebsite__c}}`, `{{SalesTransactionName}}`, `{{TotalAmount}}`.
- One table row per quote line, between `{{#SalesTransactionItem}}` and `{{/SalesTransactionItem}}`: `{{ProductName}}`, `{{ListPrice}}`, `{{Quantity}}`, `{{Discount}}`, `{{NetUnitPrice}}`, `{{TotalLineAmount}}`.

**If the designer won't save the upload** (no Save button, no preview), the file ends up in your own Files without being attached to the template, and requests fail. Check it is attached:

```bash
sf data query --target-org <alias> -q "SELECT Name, ContentDocumentId FROM DocumentTemplateContentDoc WHERE DocumentTemplate.Name = 'Basic Quote Template'"
```

If that returns nothing, attach it yourself. This is what the designer does, and how we fixed it on 16/11/2026. Find the three Ids first:

| Id | Where to find it |
|---|---|
| `<file Id>` (starts 069) | ContentDocument, Title 'Basic Quote Template' |
| `<library Id>` (starts 058) | ContentWorkspace, Name 'Docgen Document Template Library' |
| `<template Id>` (starts 2dt) | DocumentTemplate, Name 'Basic Quote Template' |

Then:

```bash
# put the file in the template library
sf data create record --target-org <alias> --sobject ContentDocumentLink \
  --values "ContentDocumentId=<file Id> LinkedEntityId=<library Id> ShareType=I Visibility=AllUsers"
# attach it to the template
sf data create record --target-org <alias> --sobject DocumentTemplateContentDoc \
  --values "Name='Basic Quote Template' DocumentTemplateId=<template Id> ContentDocumentId=<file Id> FileStageType=Original"
```

### 4. Add the button to the Quote page

1. Open a quote → gear → **Edit Page** (Lightning App Builder) on the active Quote Record Page (ours: Quote_Record_Page3).
2. Select the **Highlights Panel**. Under the actions, **Add Action** → **Document Generation**. Drag it into the first three if you want it showing rather than under ▼.
   - If your page takes its actions from the page layout, add it in the Quote page layout's **Mobile & Lightning Actions** section instead.
3. Save, and activate if the page isn't active yet.

## Running it

1. Open a quote → **Document Generation** (under ▼ unless you moved it).
2. Choose **Basic Quote Template** → **Next**.
3. The confirmation screen shows the file name. Click **Finish**.
4. The PDF is attached to the quote's **Notes & Attachments**: in 2–5 s for small quotes, and about 50 s at 15,000 lines (518 pages, 6.2 MB on 12/11/2026). Refresh the page to see it. Each run adds a new file.
5. Each request is a **Document Generation Process** record. When it fails, its Status is **Failure** and the reason is in its response fields.

## Checking from the command line

```bash
# the latest requests and their outcome
sf data query --target-org <alias> -q "SELECT CreatedDate, Status, ReferenceObject, ResponseText FROM DocumentGenerationProcess ORDER BY CreatedDate DESC LIMIT 5"
```

## Timed tests

The timed results (`6 Results/Pass1_W27_Document_Generation_results.csv` and `Pass2_…`) come from `5 UI Test Harness/dg_test.py` and `run_dg.sh`, run on 12/11/2026. Back then the flow ran from a Document Generation tab on the Quote page, with an earlier template. The script still clicks that tab, so it needs updating for the button before it's re-run.
