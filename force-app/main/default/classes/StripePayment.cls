/**
 * StripePayment
 *
 * One Stripe event, reduced to what Salesforce needs, plus the rules for applying it.
 */
public with sharing class StripePayment {

    public static final String PENDING = 'Pending';
    public static final String PAID = 'Paid';
    public static final String FAILED = 'Failed';
    public static final String PARTIALLY_REFUNDED = 'Partially Refunded';
    public static final String REFUNDED = 'Refunded';

    /** Events can arrive late or out of order. A payment never moves to a lower rank. */
    private static final Map<String, Integer> RANK = new Map<String, Integer>{
        PENDING => 1, FAILED => 1, PAID => 2, PARTIALLY_REFUNDED => 3, REFUNDED => 4
    };

    public Id opportunityId;
    public String paymentIntentId;
    public String status;
    public Decimal amountPaid;
    public Decimal amountRefunded;
    public String currencyCode;
    public Datetime occurredAt;
    public String error;

    public static StripePayment parse(String eventType, String payload) {
        Map<String, Object> event = (Map<String, Object>) JSON.deserializeUntyped(payload);
        Map<String, Object> data = (Map<String, Object>) event.get('data');
        Map<String, Object> source = (Map<String, Object>) data.get('object');

        StripePayment payment = new StripePayment();
        payment.opportunityId = findOpportunityId(source);
        payment.currencyCode = source.get('currency') == null ? null : ((String) source.get('currency')).toUpperCase();
        payment.occurredAt = Datetime.newInstance(Long.valueOf(String.valueOf(event.get('created'))) * 1000);

        if (eventType.startsWith('checkout.session.')) {
            payment.paymentIntentId = (String) source.get('payment_intent');
            payment.status = checkoutStatus(eventType, (String) source.get('payment_status'));
            if (payment.status == PAID) {
                payment.amountPaid = StripeAmount.toDecimal(source.get('amount_total'), payment.currencyCode);
            }
        } else if (eventType == 'payment_intent.payment_failed') {
            payment.paymentIntentId = (String) source.get('id');
            payment.status = FAILED;
            Map<String, Object> lastError = (Map<String, Object>) source.get('last_payment_error');
            payment.error = lastError == null ? null : (String) lastError.get('message');
        } else {
            payment.paymentIntentId = (String) source.get('payment_intent');
            payment.status = source.get('refunded') == true ? REFUNDED : PARTIALLY_REFUNDED;
            payment.amountRefunded = StripeAmount.toDecimal(source.get('amount_refunded'), payment.currencyCode);
        }
        return payment;
    }

    /** Writes this payment to the Opportunity. Returns false when a newer state is already there. */
    public Boolean applyTo(Opportunity record, String paidStage) {
        Boolean samePayment = record.Stripe_Payment_Intent__c == null
            || record.Stripe_Payment_Intent__c == paymentIntentId;
        Integer currentRank = RANK.get(record.Stripe_Payment_Status__c);
        Boolean alreadyPaid = currentRank != null && currentRank >= RANK.get(PAID);
        if (samePayment && currentRank != null && RANK.get(status) < currentRank) {
            return false;
        }
        // After a successful payment, only another successful payment can replace it.
        if (!samePayment && alreadyPaid && status != PAID) {
            return false;
        }
        if (status == PARTIALLY_REFUNDED && samePayment && record.Stripe_Amount_Refunded__c > amountRefunded) {
            return false;
        }

        record.Stripe_Payment_Status__c = status;
        record.Stripe_Payment_Intent__c = paymentIntentId;
        record.Stripe_Currency__c = currencyCode;
        record.Stripe_Last_Error__c = error == null ? null : error.left(255);
        if (status == PAID) {
            record.Stripe_Amount_Paid__c = amountPaid;
            record.Stripe_Amount_Refunded__c = null;
            record.Stripe_Paid_At__c = occurredAt;
            if (String.isNotBlank(paidStage) && coversAmount(record)) {
                record.StageName = paidStage;
            }
        }
        if (amountRefunded != null) {
            record.Stripe_Amount_Refunded__c = amountRefunded;
        }
        return true;
    }

    /**
     * The customer can edit client_reference_id in a Payment Link, so "Paid" alone is not enough
     * to close a deal. The amount must cover the Opportunity, in the default currency.
     * In multi-currency orgs, compare with Opportunity.CurrencyIsoCode instead.
     */
    private Boolean coversAmount(Opportunity record) {
        return record.Amount != null
            && amountPaid >= record.Amount
            && currencyCode == UserInfo.getDefaultCurrency();
    }

    private static String checkoutStatus(String eventType, String paymentStatus) {
        if (eventType == 'checkout.session.async_payment_failed') {
            return FAILED;
        }
        // Bank debits and similar methods complete the checkout first and pay days later.
        return paymentStatus == 'unpaid' ? PENDING : PAID;
    }

    private static Id findOpportunityId(Map<String, Object> source) {
        Map<String, Object> metadata = (Map<String, Object>) source.get('metadata');
        String value = metadata == null ? null : (String) metadata.get('opportunity_id');
        if (String.isBlank(value)) {
            value = (String) source.get('client_reference_id');
        }
        try {
            Id candidate = String.isBlank(value) ? null : Id.valueOf(value);
            return candidate != null && candidate.getSObjectType() == Opportunity.SObjectType ? candidate : null;
        } catch (Exception notAnId) {
            return null;
        }
    }
}
