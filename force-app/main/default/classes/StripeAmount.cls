/**
 * StripeAmount
 *
 * Stripe sends amounts in the smallest currency unit: 1050 is 10.50 USD, but 1050 JPY and 1.050 KWD.
 */
public with sharing class StripeAmount {

    private static final Set<String> ZERO_DECIMAL = new Set<String>{
        'BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG',
        'RWF', 'VND', 'VUV', 'XAF', 'XOF', 'XPF'
    };
    private static final Set<String> THREE_DECIMAL = new Set<String>{ 'BHD', 'JOD', 'KWD', 'OMR', 'TND' };

    public static Decimal toDecimal(Object minorUnits, String currencyCode) {
        if (minorUnits == null) {
            return null;
        }
        Decimal amount = Decimal.valueOf(String.valueOf(minorUnits));
        String code = currencyCode == null ? '' : currencyCode.toUpperCase();
        if (ZERO_DECIMAL.contains(code)) {
            return amount;
        }
        return THREE_DECIMAL.contains(code) ? amount.divide(1000, 3) : amount.divide(100, 2);
    }
}
