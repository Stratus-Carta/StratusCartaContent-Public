# Category Based Configurator

Open a **different product configurator for the same product**, based on the category the rep is browsing in Revenue Cloud. From the Stratus Carta video *Dynamic Category Based Product Configurator Flow*.

In the video, a coffee company buys one broadband plan for a small café and a head office. The café gets a short guided flow, the head office gets the full configurator. Same product, no duplicate.

Out of the box, a product has exactly one configurator flow, assigned through a Product Configuration Flow Assignment. That breaks down when one product is sold in more than one context. A small site needs a few quick questions; a head office needs every option.

This sample assigns such products to one **router flow**. The router looks up which configurator to open in custom metadata and runs it with the same `configuratorContext` the platform supplies.

> **The routing condition is replaceable.** This version routes on the **Product Discovery category** the rep configured the product from, because the grid gives no other way to know it. The router itself only needs a key to look up. You can route on any other condition: a quote field, the account segment, the sales channel, the user's profile, or a mix of these. See [Changing the routing condition](#changing-the-routing-condition).

---

## When to use it

- A product must open a **guided flow in one context and the standard configurator in another**.
- Different teams or channels need **different configuration experiences** for the same product.
- You want admins to change which configurator opens **without a deployment**.

## How it works

```mermaid
sequenceDiagram
    autonumber
    actor Rep
    participant Grid as Product grid (standard)
    participant Listener as productDiscoveryCategoryListener
    participant Store as Session storage (browser tab)
    participant Router as Product_Configurator_Category_Router<br/>+ configuratorFlowLauncher
    participant Apex as ConfiguratorRouterController<br/>+ mapping metadata
    participant Flow as Mapped configurator flow

    Rep->>Grid: picks a category
    Grid-->>Listener: active category link matches a CSS rule
    Listener->>Store: productDiscovery.browsedCategory.<quoteId> = "category name"
    Rep->>Grid: clicks Configure
    Listener->>Store: stores the name again (click, capture phase)
    Grid->>Router: starts the product's assigned configurator flow
    Router->>Store: reads the key for its quote, then deletes it
    Router->>Apex: resolveFlow(productId, categoryName)
    Apex-->>Router: flow API name (mapping, else org default)
    Router->>Flow: runs it with the same configuratorContext
```

**1. Capture.** Lightning Web Security blocks custom code from reading the standard grid's DOM, and the grid exposes the selected category in no event or output. It does mark the active category link with `slds-is-active` and the category name in `data-label`, and a page stylesheet can match that. The listener injects one CSS rule per mapped category name. Each rule gives the listener's own hidden element a different animation, so `animationstart` tells it which category is active. No script touches the grid.

**2. Hand off.** The listener stores only the category name, under a key that includes the quote Id: `productDiscovery.browsedCategory.<quoteId>`. The launcher reads the key for its own quote and deletes it straight away.

**3. Choose.** `ConfiguratorRouterController.resolveFlow` finds the mapping with the same product code and category name. With no match it returns the org's default Product Configuration Flow. The launcher then runs that flow inside itself with `lightning-flow`. A Flow subflow element can only call a fixed flow, so this is what makes the target dynamic.

```mermaid
flowchart LR
    A[Product code + category name] --> B{Mapping with the same<br/>product and category?}
    B -- yes --> C[Open the mapping's flow]
    B -- "no, or nothing stored" --> D[Open the org default configurator]
```

### Session storage behaviour

```mermaid
stateDiagram-v2
    [*] --> Empty
    Empty --> Stored: rep picks a mapped category
    Stored --> Empty: Configure, launcher reads then deletes
    Empty --> Stored: next click on the browse screen
    Stored --> Empty: All Products, unmapped category, close or leave the page
```

- Session storage belongs to one browser tab; other tabs, windows and orgs never see it.
- The quote Id in the key keeps quotes open in different **console tabs** of the same browser tab apart.
- The value is written only while the listener's screen is visible, so a hidden console tab cannot overwrite it.
- Lightning Web Security stores the key under a namespace prefix. In DevTools it appears as `LSKey[c]productDiscovery.browsedCategory.<quoteId>`.

## What's included

| Type | API name | Purpose |
| --- | --- | --- |
| LWC | `productDiscoveryCategoryListener` | Goes on the Discover Products screen and stores the browsed category name for the quote. |
| LWC | `configuratorFlowLauncher` | Reads and deletes the name, asks Apex for the flow, and runs it with the same `configuratorContext`. |
| Apex | `ConfiguratorRouterController` | `getCategoryNames()` for the listener; `resolveFlow(productId, categoryName)` for the launcher. |
| Apex test | `ConfiguratorRouterControllerTest` | Covers the mapping match, the org-default fallback and the category list. |
| LWC | `guidedConfigurator` | Example target: a short step-by-step configurator (speed, extras, review) that drives the standard Data Manager. |
| Flow | `Small_Site_Guided_Configurator` | Example target flow that uses `guidedConfigurator`. Attribute, included and offered options are inputs on the screen. |
| Flow | `Product_Configurator_Category_Router` | The configurator flow you assign to routed products. One screen holding the launcher. |
| Custom metadata | `ProductCategoryConfiguratorMapping__mdt` | The routing table: Product Code, Category Name, Flow API Name. Includes a layout and an "All Mappings" list view. |
| Permission set | `Configure_Products_By_Category` | Apex class access for sales users. |
| Example | `examples/customMetadata/…Example_Guided_Mapping` | A sample mapping record to copy. |
| Example | `examples/discover-products-listener-field.xml` | The field to add to your Discover Products flow. |
| Example | `examples/assign-products-to-router.apex` | Registers the router and assigns products to it. |

## Prerequisites

- Revenue Cloud with **Product Discovery** and **Product Configurator** enabled, and a default Product Configuration Flow set.
- **Lightning Web Security** enabled (the default for orgs created from Winter '23).
- A **custom Discover Products flow** (for example a clone of the standard one) that shows the Product List Page Container and has a `recordId` input holding the quote Id.
- Each target configurator flow must be an active screen flow with a `configuratorContext` input (`ProductConfig__ConfiguratorContext`), like the Default Product Configurator Flow and its clones.

## Install

1. **Deploy the metadata.**
   ```bash
   sf project deploy start -o <alias> -x manifest/package.xml
   ```
2. **Add the listener to your Discover Products flow.** Retrieve the live flow, add the field from `examples/discover-products-listener-field.xml` to the screen that holds the product list, and deploy it as a new version. You can also add it in Flow Builder: drop **Product Discovery Category Listener** on that screen and set **Quote Id** to `{!recordId}`.
3. **Add your mappings.** In Setup, open Custom Metadata Types, then Product Category Configurator Mapping, then Manage Records. Or copy the example record into `force-app/main/default/customMetadata/` and deploy it.
4. **Route the products.** Edit `PRODUCT_CODES` in `examples/assign-products-to-router.apex` and run it. It creates a Product Configuration Flow for `Product_Configurator_Category_Router` and assigns the products to it. A product can have only one primary configurator flow, so remove any existing assignment for these products first.
5. **Grant access.** Assign `Configure_Products_By_Category` to sales users, or add it to their permission set groups.

## Configure the mappings

| Field | API name | Rule |
| --- | --- | --- |
| Product Code | `ProductCode__c` | Product2.ProductCode. Codes keep mappings portable across orgs. |
| Category Name | `CategoryName__c` | The category the product is listed in, exactly as shown in Product Discovery. |
| Flow API Name | `FlowApiName__c` | An active screen flow that accepts `configuratorContext`. |

Changes apply to the next Browse Catalogs visit, with no deployment. A product configured from All Products, search, or a category without a mapping opens the org default configurator.

## Verify it in Chrome DevTools

1. Open a draft quote and press **Cmd+Option+I** (Mac) or **F12** (Windows).
2. Open **Application**, then **Session storage**, then your Lightning domain (`https://<my-domain>.lightning.force.com`).
3. Type `browsedCategory` in the Filter box.
4. Click **Browse Catalogs** and pick a mapped category. The key `LSKey[c]productDiscovery.browsedCategory.<quoteId>` appears, holding the category name.
5. Click **Configure** on a routed product. The mapped flow opens and the key disappears.

From the Console, with context "top":

```js
Object.entries(sessionStorage).filter(([key]) => key.includes('browsedCategory'))
```

## Changing the routing condition

The category is one routing condition. The router pattern works with any condition that can be turned into a lookup key. Only two pieces are condition-specific:

| Piece | Category version | To route on something else |
| --- | --- | --- |
| **Where the condition comes from** | `productDiscoveryCategoryListener` captures it in the browser, because the grid does not expose it. | If the condition lives on a record, drop the listener. Read it server-side in `resolveFlow` from `configuratorContext.transactionId` (the quote), its account, or the running user. |
| **How it is matched** | `resolveFlow` matches Product Code + Category Name in the custom metadata. | Add or replace columns in the metadata, for example `QuoteFieldName__c` + `QuoteFieldValue__c`, `SalesChannel__c`, `AccountSegment__c`, `ProfileName__c`, and match on them in `resolveFlow`. |

Everything else stays as it is: the router flow, the launcher that runs the chosen flow with the same `configuratorContext`, the product assignment, and the org-default fallback.

Examples:

- **By sales channel.** Partner users get a simplified guided flow and direct sales reps get the full configurator. Match on the running user's profile or a channel field on the quote.
- **By customer segment.** Enterprise accounts get an advanced configurator and SMB accounts get a quick-quote flow. Look up the quote's account in `resolveFlow`.
- **By quote type.** New sales open a guided flow and amendments open the standard configurator. Match on a quote field.
- **By several conditions.** Put all the condition fields in the metadata and pick the first row where every filled-in field matches.

When the condition is available on the server, no browser storage is needed at all. The category version only uses it because the category exists solely in the rep's browser.

## Limits and considerations

- **Grid markup dependency.** Capture relies on the active category link carrying `slds-is-active` and `data-label`. A Salesforce release that changes this markup stops capture; routed products then open the org default configurator. Recheck after each upgrade.
- **Exact names.** Mappings match the category name exactly. Renaming a category needs the same rename in its mappings.
- **Reconfigure from the quote lines** opens the org default, because no category is being browsed there. Route that case with a server-side condition if it matters.
- **Context copy.** The launcher passes the platform's `configuratorContext` object through unchanged. Target flows get the same input they would get if the platform had launched them directly.
- **Tests.** `ConfiguratorRouterControllerTest` needs an active router flow in the org, because Salesforce only accepts an active flow as a Product Configuration Flow. Deploy the flow with the classes.
- **Crash or duplicated tab.** A value stored just before a browser crash, or copied into a duplicated browser tab, stays until it is read or the rep clicks on a browse screen for that quote again.

## Disclaimer

Sample code from a Stratus Carta video, provided as is. Test it in a sandbox before you use it in production.
