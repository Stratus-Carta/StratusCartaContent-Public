#!/usr/bin/env python3
"""Loads migrated assets from the CSV templates in this folder into a Revenue Cloud org.
Reads the CSVs in load order, resolves the readable keys (account names, product codes, selling model names...)
to Salesforce ids, and inserts only what is missing, so it can be re-run.
Uses the sf CLI for auth (no tokens handled here).

Usage:  SF_ORG=<alias> python3 load.py        (KEY_PREFIX = the prefix of your Asset_Key values, default NWC-)
This is a sample loader for a few hundred rows. For a real migration use your ETL tool with the same mapping."""
import csv, json, os, subprocess, sys, tempfile
ORG = os.environ.get("SF_ORG") or sys.exit("set SF_ORG=<org alias>")
PREFIX = os.environ.get("KEY_PREFIX", "NWC-")
HERE = os.path.dirname(os.path.abspath(__file__))
API = "v68.0"

def sf(args):
    p = subprocess.run(["sf"] + args, capture_output=True, text=True, env={**os.environ, "SF_AUTOUPDATE_DISABLE": "true"})
    out = p.stdout
    try:
        return json.loads(out[out.index("{"):])
    except Exception:
        sys.exit("sf failed: " + (p.stderr or out)[:500])

def soql(q):
    r = sf(["data", "query", "-o", ORG, "-q", q, "--json"])
    if r.get("status") != 0:
        sys.exit("query failed: " + q + " " + str(r.get("message")))
    return r["result"]["records"]

def rest(method, path, body=None):
    args = ["api", "request", "rest", f"/services/data/{API}/{path}", "-o", ORG, "-X", method, "-H", "Sforce-Duplicate-Rule-Header:allowSave=true"]
    tmp = None
    if body is not None:
        tmp = tempfile.NamedTemporaryFile("w", suffix=".json", delete=False); json.dump(body, tmp); tmp.close()
        args += ["-b", "@" + tmp.name]
    p = subprocess.run(["sf"] + args, capture_output=True, text=True)
    if tmp: os.unlink(tmp.name)
    out = p.stdout
    try:
        return json.loads(out[min(i for i in (out.find("["), out.find("{")) if i >= 0):])
    except Exception:
        sys.exit("rest failed: " + (p.stderr or out)[:500])

def insert(sobject, recs):
    ids = []
    for i in range(0, len(recs), 200):
        chunk = [{"attributes": {"type": sobject}, **r} for r in recs[i:i+200]]
        res = rest("POST", "composite/sobjects", {"allOrNone": True, "records": chunk})
        for r in res:
            if not r.get("success"):
                sys.exit(f"{sobject} insert failed: {json.dumps(r.get('errors'))[:600]}")
            ids.append(r["id"])
    return ids

def readcsv(name):
    with open(os.path.join(HERE, name), newline="") as f:
        return list(csv.DictReader(f))

def dt(d):  # date or datetime string -> ISO datetime
    return d if "T" in d else d + "T00:00:00.000Z"

def q(s): return "'" + s.replace("'", "\\'") + "'"

# ---------- lookups ----------
rts = soql("SELECT Id, DeveloperName FROM RecordType WHERE SobjectType='Account' AND IsActive=true")
rt = {r["DeveloperName"]: r["Id"] for r in rts}
asset_fields = {f["name"] for f in sf(["sobject", "describe", "-o", ORG, "-s", "Asset", "--json"])["result"]["fields"]}
has_flag = "SC_Asset_Migration__c" in asset_fields
if not has_flag: print("note: SC_Asset_Migration__c not on Asset yet; loading without it (re-run load.sh later to set it)")

# ---------- 00 accounts ----------
acct = {}
for r in readcsv("00_Account.csv"):
    parent = soql(f"SELECT Id FROM Account WHERE Name={q(r['ParentAccount'])} AND ParentId=null LIMIT 1")
    if not parent: sys.exit("parent account missing: " + r["ParentAccount"])
    pid = parent[0]["Id"]
    ex = soql(f"SELECT Id FROM Account WHERE Name={q(r['Name'])} AND ParentId='{pid}'")
    if ex: acct[r["Name"]] = ex[0]["Id"]
    else:
        acct[r["Name"]] = insert("Account", [{"Name": r["Name"], "ParentId": pid, **({"RecordTypeId": rt[r["RecordType"]]} if r.get("RecordType") in rt else {}), "BillingStreet": r["BillingStreet"],
            "BillingCity": r["BillingCity"], "BillingState": r["BillingState"], "BillingPostalCode": r["BillingPostalCode"], "BillingCountry": r["BillingCountry"]}])[0]
        print("account created:", r["Name"])
    acct[r["ParentAccount"]] = pid
for r in readcsv("00_Contact.csv"):
    if not soql(f"SELECT Id FROM Contact WHERE Email={q(r['Email'])} AND AccountId='{acct[r['Account']]}'"):
        insert("Contact", [{"AccountId": acct[r["Account"]], "FirstName": r["FirstName"], "LastName": r["LastName"], "Title": r["Title"], "Email": r["Email"],
            "Phone": r["Phone"], "MailingStreet": r["MailingStreet"], "MailingCity": r["MailingCity"], "MailingState": r["MailingState"], "MailingPostalCode": r["MailingPostalCode"]}])
        print("contact created:", r["FirstName"], r["LastName"])

# ---------- catalog ----------
codes = sorted({r["Product_Code"] for r in readcsv("01_Asset.csv")})
prod = {p["ProductCode"]: p["Id"] for p in soql("SELECT Id,ProductCode FROM Product2 WHERE ProductCode IN (%s)" % ",".join(q(c) for c in codes))}
pbe = {p["Product2Id"]: p["Id"] for p in soql("SELECT Id,Product2Id FROM PricebookEntry WHERE Pricebook2.IsStandard=true AND IsActive=true AND Product2Id IN (%s)" % ",".join(q(i) for i in prod.values()))}
psm = {p["Name"]: p["Id"] for p in soql("SELECT Id,Name FROM ProductSellingModel")}
prorate = {p["Name"]: p["Id"] for p in soql("SELECT Id,Name FROM ProrationPolicy")}
prc = {(p["ParentProductId"], p["ChildProductId"]): p for p in soql("SELECT Id,ParentProductId,ChildProductId,ProductRelationshipTypeId FROM ProductRelatedComponent")}
attrdef = {a["Name"]: a["Id"] for a in soql("SELECT Id,Name FROM AttributeDefinition")}

# ---------- 01 Asset ----------
existing = {a["ExternalIdentifier"]: a["Id"] for a in soql("SELECT Id,ExternalIdentifier FROM Asset WHERE ExternalIdentifier LIKE '" + PREFIX + "%'")}
asset = dict(existing)
todo = []
for r in readcsv("01_Asset.csv"):
    if r["Asset_Key"] in existing: continue
    rec = {"Name": r["Name"], "AccountId": acct[r["Account"]], "CurrentServiceAccountId": acct[r["ServiceAccount"]], "Product2Id": prod[r["Product_Code"]],
           "LifecycleStartDate": dt(r["LifecycleStartDate"]), "CurrentQuantity": float(r["CurrentQuantity"]), "Quantity": float(r["Quantity"]),
           "Price": float(r["Price"]), "CurrentMrr": float(r["CurrentMrr"]), "CurrentAmount": float(r["CurrentAmount"]),
           "TotalLifecycleAmount": float(r["TotalLifecycleAmount"]), "HasLifecycleManagement": r["HasLifecycleManagement"] == "TRUE",
           "DoesAutomaticallyRenew": r["DoesAutomaticallyRenew"] == "TRUE", "ExternalIdentifier": r["ExternalIdentifier"], "Description": r["Description"]}
    if r["RenewalTermUnit"]: rec["RenewalTerm"] = float(r["RenewalTerm"]); rec["RenewalTermUnit"] = r["RenewalTermUnit"]
    if has_flag: rec["SC_Asset_Migration__c"] = r["SC_Asset_Migration__c"] == "TRUE"
    todo.append((r["Asset_Key"], rec))
if todo:
    for (k, _), i in zip(todo, insert("Asset", [r for _, r in todo])): asset[k] = i
    print("assets created:", len(todo))
if has_flag:  # re-run safety: make sure the flag is set on every loaded asset
    unflagged = soql("SELECT Id FROM Asset WHERE ExternalIdentifier LIKE '" + PREFIX + "%' AND SC_Asset_Migration__c=false")
    for i in range(0, len(unflagged), 200):
        rest("PATCH", "composite/sobjects", {"allOrNone": True, "records": [{"attributes": {"type": "Asset"}, "Id": a["Id"], "SC_Asset_Migration__c": True} for a in unflagged[i:i+200]]})
    if unflagged: print("flag set on", len(unflagged), "assets")
aid = ",".join(q(i) for i in asset.values())

# ---------- 02 AssetAction ----------
act = {r["Asset_Key"]: r["Id"] for r in soql(f"SELECT Id,AssetId,Asset.ExternalIdentifier FROM AssetAction WHERE AssetId IN ({aid})") for r in [{"Asset_Key": r["Asset"]["ExternalIdentifier"], "Id": r["Id"]}]}
akey = {}  # action key -> id
todo = []
for r in readcsv("02_AssetAction.csv"):
    if r["Asset_Key"] in act: akey[r["Action_Key"]] = act[r["Asset_Key"]]; continue
    todo.append((r["Action_Key"], {"AssetId": asset[r["Asset_Key"]], "Type": r["Type"], "CategoryEnum": r["CategoryEnum"], "ActionDate": dt(r["ActionDate"]),
        "QuantityChange": float(r["QuantityChange"]), "MrrChange": float(r["MrrChange"]), "Amount": float(r["Amount"]),
        "TotalInitialSaleAmount": float(r["TotalInitialSaleAmount"]), "TotalQuantity": float(r["TotalQuantity"]), "TotalMrr": float(r["TotalMrr"])}))
for (k, _), i in zip(todo, insert("AssetAction", [r for _, r in todo]) if todo else []): akey[k] = i
print("asset actions created:", len(todo))

# ---------- 03 AssetActionSource ----------
have = {r["AssetActionId"] for r in soql("SELECT AssetActionId FROM AssetActionSource WHERE AssetActionId IN (%s)" % ",".join(q(i) for i in akey.values()))}
todo = []
for r in readcsv("03_AssetActionSource.csv"):
    if akey[r["Action_Key"]] in have: continue
    pid = prod[r["Product_Code"]]
    rec = {"AssetActionId": akey[r["Action_Key"]], "StartDate": dt(r["StartDate"]), "TransactionDate": r["TransactionDate"], "Quantity": float(r["Quantity"]),
        "UnitPrice": float(r["UnitPrice"]), "ListPrice": float(r["ListPrice"]), "NetUnitPrice": float(r["TotalLineAmount_Net"]), "TotalLineAmount": float(r["TotalLineAmount_Net"]),
        "ProductAmount": float(r["ProductAmount"]), "TotalPrice": float(r["TotalPrice"]), "PricingTermCount": float(r["PricingTermCount"]),
        "PricebookEntryId": pbe[pid], "ProductSellingModelId": psm[r["SellingModel"]], "ServiceAccountId": acct[r["ServiceAccount"]], "ExternalReference": r["ExternalReference"]}
    if r["PeriodBoundary"]: rec["PeriodBoundary"] = r["PeriodBoundary"]
    if r["ProrationPolicy"]: rec["ProrationPolicyId"] = prorate[r["ProrationPolicy"]]
    todo.append(rec)
if todo: insert("AssetActionSource", todo)
print("asset action sources created:", len(todo))

# ---------- 04 AssetStatePeriod ----------
have = {r["AssetId"]: r["Id"] for r in soql(f"SELECT Id,AssetId FROM AssetStatePeriod WHERE AssetId IN ({aid})")}
pkey = {}; todo = []
for r in readcsv("04_AssetStatePeriod.csv"):
    if asset[r["Asset_Key"]] in have: pkey[r["Period_Key"]] = have[asset[r["Asset_Key"]]]; continue
    todo.append((r["Period_Key"], {"AssetId": asset[r["Asset_Key"]], "StartDate": dt(r["StartDate"]), "Quantity": float(r["Quantity"]), "Amount": float(r["Amount"]),
        "Mrr": float(r["Mrr"]), "ServiceAccountId": acct[r["ServiceAccount"]]}))
for (k, _), i in zip(todo, insert("AssetStatePeriod", [r for _, r in todo]) if todo else []): pkey[k] = i
print("asset state periods created:", len(todo))

# ---------- 05 AssetStatePeriodAttribute ----------
have = {r["AssetStatePeriodId"] for r in soql("SELECT AssetStatePeriodId FROM AssetStatePeriodAttribute WHERE AssetStatePeriodId IN (%s)" % ",".join(q(i) for i in pkey.values()))}
todo = []
for r in readcsv("05_AssetStatePeriodAttribute.csv"):
    if pkey[r["Period_Key"]] in have: continue
    rec = {"AssetStatePeriodId": pkey[r["Period_Key"]], "AttributeDefinitionId": attrdef[r["AttributeName"]]}
    if r["AttributeValue"]: rec["AttributeValue"] = r["AttributeValue"]
    todo.append(rec)
if todo: insert("AssetStatePeriodAttribute", todo)
print("asset state period attributes created:", len(todo))

# ---------- 06 AssetRelationship ----------
have = {(r["AssetId"], r["RelatedAssetId"]) for r in soql(f"SELECT AssetId,RelatedAssetId FROM AssetRelationship WHERE AssetId IN ({aid})")}
todo = []
for r in readcsv("06_AssetRelationship.csv"):
    a, b = asset[r["Asset_Key_Bundle"]], asset[r["Asset_Key_Component"]]
    if (a, b) in have: continue
    c = prc[(prod[r["Parent_Product_Code"]], prod[r["Component_Product_Code"]])]
    todo.append({"AssetId": a, "RelatedAssetId": b, "FromDate": dt(r["FromDate"]), "AssetRole": r["AssetRole"], "RelatedAssetRole": r["RelatedAssetRole"],
        "ProductRelationshipTypeId": c["ProductRelationshipTypeId"], "ProductRelatedComponentId": c["Id"], "GroupingKey": r["GroupingKey"],
        "RelatedAssetPricing": r["RelatedAssetPricing"], "RelatedAssetQtyScaleMethod": r["RelatedAssetQtyScaleMethod"]})
if todo: insert("AssetRelationship", todo)
print("asset relationships created:", len(todo))
print("done")
