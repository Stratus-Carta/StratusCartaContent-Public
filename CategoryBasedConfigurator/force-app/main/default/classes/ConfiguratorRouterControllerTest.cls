/**
 * @description Tests for ConfiguratorRouterController: mapped category, unmapped category,
 * no category, no product, and the error path.
 */
@IsTest
private class ConfiguratorRouterControllerTest {
    private static final String CODE = 'ROUTER-TEST-PLAN';
    private static final String CATEGORY = 'Small Sites';
    private static final String GUIDED = 'Test_Guided_Flow';
    // Salesforce only accepts an active flow here, so the tests use the flow in this package.
    private static final String STANDARD = 'Product_Configurator_Category_Router';

    @TestSetup
    static void setup() {
        insert new Product2(Name = 'Router Test Plan', ProductCode = CODE, IsActive = true);
    }

    private static void useMapping() {
        ConfiguratorRouterController.mappings = new List<ProductCategoryConfiguratorMapping__mdt>{
            new ProductCategoryConfiguratorMapping__mdt(ProductCode__c = CODE, CategoryName__c = CATEGORY, FlowApiName__c = GUIDED),
            new ProductCategoryConfiguratorMapping__mdt(ProductCode__c = 'OTHER', CategoryName__c = CATEGORY, FlowApiName__c = 'Other_Flow')
        };
    }

    private static void insertDefaultFlow() {
        insert new ProductConfigurationFlow(FlowIdentifier = STANDARD, Status = 'Active', IsDefault = true);
    }

    private static Id productId() {
        return [SELECT Id FROM Product2 WHERE ProductCode = :CODE LIMIT 1].Id;
    }

    @IsTest
    static void categoryNamesAreDistinct() {
        useMapping();
        Assert.areEqual(new List<String>{ CATEGORY }, ConfiguratorRouterController.getCategoryNames());
    }

    @IsTest
    static void orgMappingsAreReadByDefault() {
        Assert.isNotNull(ConfiguratorRouterController.getCategoryNames());
    }

    @IsTest
    static void mappedCategoryOpensItsFlow() {
        useMapping();
        insertDefaultFlow();
        Assert.areEqual(GUIDED, ConfiguratorRouterController.resolveFlow(productId(), CATEGORY));
    }

    @IsTest
    static void otherCategoryOpensTheDefault() {
        useMapping();
        insertDefaultFlow();
        Assert.areEqual(STANDARD, ConfiguratorRouterController.resolveFlow(productId(), 'Fiber'));
    }

    @IsTest
    static void noCategoryOrNoProductOpensTheDefault() {
        useMapping();
        insertDefaultFlow();
        Assert.areEqual(STANDARD, ConfiguratorRouterController.resolveFlow(productId(), null));
        Assert.areEqual(STANDARD, ConfiguratorRouterController.resolveFlow(null, CATEGORY));
    }

    @IsTest
    static void missingDefaultIsReported() {
        useMapping();
        try {
            ConfiguratorRouterController.resolveFlow(null, null);
            Assert.fail('Expected an error: no default configurator in this org');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e);
        }
    }
}
