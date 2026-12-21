/**
 * StripeSettings
 *
 * Reads the "Default" record of the protected Stripe_Settings__mdt type.
 */
public with sharing class StripeSettings {

    public class StripeSettingsException extends Exception {}

    /** Tests set this, so they never depend on records in the org. */
    @TestVisible
    private static Stripe_Settings__mdt testSettings;

    public static String signingSecret() {
        Stripe_Settings__mdt settings = load();
        if (settings == null || String.isBlank(settings.Signing_Secret__c)) {
            throw new StripeSettingsException(
                'Create a Stripe Settings record named Default and fill in the signing secret.');
        }
        return settings.Signing_Secret__c;
    }

    /** Stage for fully paid Opportunities. Null means: never change the stage. */
    public static String paidStage() {
        return load()?.Paid_Stage__c;
    }

    private static Stripe_Settings__mdt load() {
        return testSettings != null ? testSettings : Stripe_Settings__mdt.getInstance('Default');
    }
}
