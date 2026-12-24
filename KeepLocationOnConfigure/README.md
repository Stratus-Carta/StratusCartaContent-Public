# Keep Location on Configure

From the Stratus Carta video "Keep Location on Configure" (link to follow).

Salesforce Revenue Cloud (Communications Cloud), quotes with locations.

## The problem

A rep selects one or more locations on the quote and opens **Browse Catalogs**.

- **Add** puts the product on every selected location.
- **Configure**, then **Save & Exit**, saves the lines with **no location**. With several locations selected you get
  one set of lines with no location instead of one set per location.

## What this does

- **One location:** every line saved from the configurator (the product and its child lines) is saved on the selected
  location. Salesforce still does the save; a component only gives the configurator session the location, by setting
  `SalesTransactionRecipient` through the configurator's `valueChanged` message (LMS).
- **Several locations:** Salesforce saves the bundle on the first selected location. A Product Discovery component
  receives the configurator context, and an Apex Queueable copies the saved bundle (child lines, attributes,
  quantities, prices, fields) to each other selected location with Place Sales Transaction. A banner on Browse
  Catalogs shows the progress.

**Known limitation:** the rep reviews the configuration of the first location only. The copies get the same
configuration and pricing and configuration rules run for each copy, but nobody reviews them before they are saved.

## Components

| Component | Type | What it does |
|---|---|---|
| `sc_locationSync` | LWC on the configurator flow screen | Invisible. Publishes `valueChanged` with `SalesTransactionRecipient` for every new line on `lightning__productConfigurator_notification`, so Save & Exit saves the lines on the first selected location. With several locations, hands the copy request to the banner when the configurator closes. |
| `sc_copyBus` | LWC module | Shared state on the page: the locations selected in Browse Catalogs, and the copy request. |
| `sc_copyStatusBanner` | LWC on the Browse Catalogs product screen | Remembers the selected locations: listens for `SELECTED_RECIPIENT_IDS` on `lightning__commsSalesMessageChannel`, and on load asks for the current selection with `LOCATION_TAB_LOADED`, as the standard picker does. After Save & Exit, waits for the save, calls the copy and shows progress. |
| `SC_ConfigureLocationController` | Apex | Entry points for the LWCs: `getContext`, `isSaved`, `copyNow`, `queueCopies` (background fallback), `getCopyLabels`. |
| `SC_ConfigureLocationCopyQueueable` | Apex | Finds the bundle just saved and places one exact copy per other location in one Place Sales Transaction call. |
| `SC_ConfigureLocationTest` | Apex test | Tests for both classes. |
| `SC_Keep_Location_on_Configure` | Permission set | Apex class access for sales users. |
| `SC_Product_Configurator` | Flow | Copy of the standard Default Product Configurator Flow plus `sc_locationSync`. |
| `SC_Product_Discovery` | Flow | Copy of the standard Comms Product Discovery (Browse Catalogs) flow plus `sc_copyStatusBanner`; overrides the standard flow. |

## Deploy

Requires Revenue Cloud with Product Configurator and the Communications multi-location feature (API 68.0).
From this folder:

```bash
sf project deploy start --manifest manifest/package.xml -o <alias> \
  --test-level RunSpecifiedTests --tests SC_ConfigureLocationTest
```

## Post-deploy setup

1. Assign the permission set to your sales users:
   `sf org assign permset -n SC_Keep_Location_on_Configure -o <alias>`
2. Make `SC_Product_Configurator` the default product configurator flow: create (or update) a **Product Configuration
   Flow** record with Flow Identifier `SC_Product_Configurator`, Status Active and Default ticked. Or run
   `scripts/set-default-configurator.sh <alias>`, which does the same and stops if another default flow exists.
3. Make sure the `SC_Product_Discovery` flow is active (Setup > Flows). It overrides the standard Comms Product
   Discovery flow, so Browse Catalogs now shows the banner.
4. Reload the quote.

If your org already uses its own configurator or Browse Catalogs flow, skip steps 2 and 3 and add the two components
to your flows instead:

- Configurator flow screen, right after the Data Manager: **SC Location Sync**, with Transaction Id =
  `configuratorContext.transactionId`, Transaction Line Id = `configuratorContext.transactionLineId`,
  Sales Transaction Items = `<DataManager>.salesTransactionItems`, Is API In Progress = `<DataManager>.isApiInProgress`.
- Browse Catalogs product list screen (the one with the location picker): **SC Copy Status Banner**, with
  Quote Id = `recordId`.

## Tests

```bash
sf apex run test -o <alias> -n SC_ConfigureLocationTest -c -r human
```

## Uninstall

1. Deactivate `SC_Product_Discovery` (Setup > Flows) and set the `SC_Product_Configurator` Product Configuration Flow
   record to Inactive (or clear Default), so the standard flows are used again.
2. Remove the permission set assignments.
3. Delete the components (Setup > Flows, Lightning Components, Apex Classes, Permission Sets), or run
   `sf project delete source --manifest manifest/package.xml -o <alias>`.
