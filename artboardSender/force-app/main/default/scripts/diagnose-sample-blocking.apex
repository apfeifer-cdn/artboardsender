// Diagnose why "Request a Spec Sample" does or doesn't show on the review page.
// Run as Anonymous Apex (Developer Console > Debug > Open Execute Anonymous
// Window, or: sf apex run --file this-file). Read-only: it changes nothing.
// Set the Opportunity Id below, run it, and filter the log on "DIAG".

// ← paste the 15- or 18-character Id of the Opportunity the review link is for
Id opportunityId = Id.valueOf('PASTE_OPPORTUNITY_ID_HERE');

// 1. The configured blocked programs.
Artboard_Review_Setting__mdt setting = Artboard_Review_Setting__mdt.getInstance('Default');
System.debug('DIAG setting record found: ' + (setting != null));
System.debug('DIAG Sample_Blocked_Special_Programs__c = '
    + (setting == null ? '(no record)' : String.valueOf(setting.Sample_Blocked_Special_Programs__c))
    + '   (blank means the code default: Quick)');

// 2. Field type and, for a picklist, API value -> label.
Schema.DescribeFieldResult fd = Product2.Special_Program_SAP__c.getDescribe();
System.debug('DIAG Product2.Special_Program_SAP__c type = ' + fd.getType());
for (Schema.PicklistEntry e : fd.getPicklistValues()) {
    System.debug('DIAG   picklist value "' + e.getValue() + '" label "' + e.getLabel() + '" active=' + e.isActive());
}

// 3. Artboards on the Opportunity, and the products each name matches.
Set<String> codes = new Set<String>();
for (Artboard__c ab : [
    SELECT Name, Status__c FROM Artboard__c
    WHERE Opportunity__c = :opportunityId ORDER BY Name
]) {
    System.debug('DIAG artboard "' + ab.Name + '" status ' + ab.Status__c);
    codes.add(ab.Name.trim().toUpperCase());
}
if (codes.isEmpty()) System.debug('DIAG no artboards on this Opportunity');

Set<String> onLineItems = new Set<String>();
for (OpportunityLineItem oli : [
    SELECT Product2.ProductCode, Product2.Name, Product2.Special_Program_SAP__c
    FROM OpportunityLineItem
    WHERE OpportunityId = :opportunityId
]) {
    String code = oli.Product2.ProductCode == null ? null : oli.Product2.ProductCode.trim().toUpperCase();
    onLineItems.add(code);
    System.debug('DIAG line item product code "' + oli.Product2.ProductCode + '" (' + oli.Product2.Name
        + ') Special Program "' + oli.Product2.Special_Program_SAP__c + '"'
        + (codes.contains(code) ? '' : '   <- no artboard with this name'));
}

for (String code : codes) {
    if (onLineItems.contains(code)) continue;
    List<Product2> products = [
        SELECT ProductCode, Name, Special_Program_SAP__c FROM Product2 WHERE ProductCode = :code
    ];
    if (products.isEmpty()) {
        System.debug('DIAG artboard "' + code + '": NO Product2 with this ProductCode -> button shows');
    }
    for (Product2 p : products) {
        System.debug('DIAG artboard "' + code + '" -> Product2 ' + p.Name
            + ' Special Program "' + p.Special_Program_SAP__c + '"');
    }
}
