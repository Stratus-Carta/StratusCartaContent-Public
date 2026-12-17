// Registers the router as a Product Configuration Flow and assigns products to it.
// Run once per org:  sf apex run -o <alias> -f examples/assign-products-to-router.apex
// Edit PRODUCT_CODES first. Products keep their other assignments untouched; a product can
// have only one primary configurator flow, so remove any existing one for these products first.
List<String> PRODUCT_CODES = new List<String>{ 'EXAMPLE_PRODUCT_CODE' };

List<ProductConfigurationFlow> existing = [
    SELECT Id FROM ProductConfigurationFlow WHERE FlowIdentifier = 'Product_Configurator_Category_Router' LIMIT 1
];
ProductConfigurationFlow router = existing.isEmpty()
    ? new ProductConfigurationFlow(FlowIdentifier = 'Product_Configurator_Category_Router', Status = 'Active', IsDefault = false)
    : existing[0];
if (existing.isEmpty()) {
    insert router;
}

List<ProductConfigFlowAssignment> assignments = new List<ProductConfigFlowAssignment>();
for (Product2 product : [SELECT Id, ProductCode FROM Product2 WHERE ProductCode IN :PRODUCT_CODES]) {
    assignments.add(new ProductConfigFlowAssignment(
        ProductConfigurationFlowId = router.Id,
        ProductId = product.Id,
        AssignmentType = 'PrimaryConfiguratorFlow'
    ));
}
insert assignments;
System.debug('Router ' + router.Id + ' assigned to ' + assignments.size() + ' product(s).');
