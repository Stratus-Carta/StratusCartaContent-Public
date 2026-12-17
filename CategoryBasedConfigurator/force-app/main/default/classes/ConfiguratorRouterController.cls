/**
 * @description Supports the Product Configurator Category Router.
 * getCategoryNames tells the category listener which categories to watch; resolveFlow
 * returns the configurator flow mapped to a product and the category it was configured
 * from in ProductCategoryConfiguratorMapping__mdt, else the org default configurator.
 * @author Kyle Tan
 */
public with sharing class ConfiguratorRouterController {

    /** Mapping rows. Tests replace them, so they do not depend on the org's metadata. */
    @TestVisible
    private static List<ProductCategoryConfiguratorMapping__mdt> mappings {
        get {
            if (mappings == null) {
                mappings = ProductCategoryConfiguratorMapping__mdt.getAll().values();
            }
            return mappings;
        }
        set;
    }

    /**
     * @description Category names used in the mappings.
     * @return distinct category names.
     */
    @AuraEnabled
    public static List<String> getCategoryNames() {
        Set<String> names = new Set<String>();
        for (ProductCategoryConfiguratorMapping__mdt mapping : mappings) {
            names.add(mapping.CategoryName__c);
        }
        return new List<String>(names);
    }

    /**
     * @description Configurator flow for a product and the category it was configured from.
     * @param productId product being configured, or null.
     * @param categoryName category the rep was browsing, or null.
     * @return flow API name.
     */
    @AuraEnabled
    public static String resolveFlow(Id productId, String categoryName) {
        try {
            if (productId != null && String.isNotBlank(categoryName)) {
                String productCode = [SELECT ProductCode FROM Product2 WHERE Id = :productId WITH USER_MODE].ProductCode;
                for (ProductCategoryConfiguratorMapping__mdt mapping : mappings) {
                    if (mapping.ProductCode__c == productCode && mapping.CategoryName__c == categoryName) {
                        return mapping.FlowApiName__c;
                    }
                }
            }
            return [SELECT FlowIdentifier FROM ProductConfigurationFlow WHERE IsDefault = true AND Status = 'Active' LIMIT 1].FlowIdentifier;
        } catch (Exception e) {
            // Surface the reason in the configurator screen; add your org's logging here if it has one.
            throw new AuraHandledException('Unable to open the configurator: ' + e.getMessage());
        }
    }
}
