// =====================================================================================
// Compare a working quote line with a non-working one (same quote, same product)
// Run as Execute Anonymous. Filter the log on "###".
//
// v2: lighter version. v1 also counted records on every related object, and one of
// those platform objects caused a server error (HTTP 500). This version only compares
// the line fields themselves, in small batches, and skips field types that can't be
// queried directly.
// =====================================================================================

// ---------------- CONFIG ----------------
Id goodLineId = '0QLXXXXXXXXXXXXXXX';   // line added via Browse Catalogs (prices correctly)
Id badLineId  = '0QLXXXXXXXXXXXXXXX';   // script-created line (Net Unit Price = 0)
Integer BATCH = 40;                     // fields per query
// ----------------------------------------

Set<String> skip = new Set<String>{ 'id', 'createddate', 'lastmodifieddate', 'systemmodstamp', 'lastvieweddate', 'lastreferenceddate' };
Set<Schema.DisplayType> okTypes = new Set<Schema.DisplayType>{
    Schema.DisplayType.STRING, Schema.DisplayType.PICKLIST, Schema.DisplayType.MULTIPICKLIST,
    Schema.DisplayType.REFERENCE, Schema.DisplayType.BOOLEAN, Schema.DisplayType.CURRENCY,
    Schema.DisplayType.DOUBLE, Schema.DisplayType.INTEGER, Schema.DisplayType.LONG,
    Schema.DisplayType.PERCENT, Schema.DisplayType.DATE, Schema.DisplayType.DATETIME,
    Schema.DisplayType.TEXTAREA
};

List<String> cols = new List<String>();
for (Schema.SObjectField f : Schema.SObjectType.QuoteLineItem.fields.getMap().values()) {
    Schema.DescribeFieldResult d = f.getDescribe();
    if (!d.isAccessible() || skip.contains(d.getName().toLowerCase()) || !okTypes.contains(d.getType())) continue;
    cols.add(d.getName());
}
cols.sort();

Set<Id> ids = new Set<Id>{ goodLineId, badLineId };
Integer diffs = 0;
System.debug(LoggingLevel.ERROR, '### ===== FIELD DIFFERENCES (manual line vs script line), ' + cols.size() + ' fields checked =====');
for (Integer i = 0; i < cols.size(); i += BATCH) {
    List<String> part = new List<String>();
    for (Integer j = i; j < Math.min(i + BATCH, cols.size()); j++) part.add(cols[j]);
    Map<Id, SObject> rows = new Map<Id, SObject>(Database.query('SELECT Id, ' + String.join(part, ',') + ' FROM QuoteLineItem WHERE Id IN :ids'));
    SObject good = rows.get(goodLineId), bad = rows.get(badLineId);
    if (good == null || bad == null) throw new IllegalArgumentException('Check both line IDs: one or both were not found.');
    for (String c : part) {
        String g = String.valueOf(good.get(c)), b = String.valueOf(bad.get(c));
        if (g != b) {
            diffs++;
            System.debug(LoggingLevel.ERROR, '### ' + c + ' | manual = ' + g + ' | script = ' + b);
        }
    }
}
System.debug(LoggingLevel.ERROR, '### ' + diffs + ' fields differ');
