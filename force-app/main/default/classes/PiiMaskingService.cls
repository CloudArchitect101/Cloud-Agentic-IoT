/*
 * PiiMaskingService.cls
 *
 * Masks personally identifiable information in free text before an agent
 * action hands it to the agent.
 *
 * This runs at the action boundary, not at the model. The Einstein Trust Layer
 * masks a prompt on its way to the LLM and puts the real values back in the
 * answer, so the person, the transcript and the logs still see them. Masking
 * here means the agent never holds the value at all, whatever the org's Trust
 * Layer settings are. There is no restore: nothing here sends text to a model
 * itself, and the Trust Layer already restores for the agent.
 *
 * Demonstrates: PII handling, data governance, compliance in a regulated
 * industry.
 */
public with sharing class PiiMaskingService {

    public class MaskResult {
        public String maskedText;
        public Integer maskedCount = 0;
    }

    // Ordering matters: email must run before phone, or the digits inside an
    // address like a1234@x.com get partially eaten by the phone pattern.
    private static final List<Pattern> PATTERNS = new List<Pattern>{
        Pattern.compile('(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}'),
        Pattern.compile('\\b(?:\\+?1[-. ]?)?\\(?\\d{3}\\)?[-. ]\\d{3}[-. ]\\d{4}\\b'),
        Pattern.compile('\\b\\d{3}-\\d{2}-\\d{4}\\b'),
        Pattern.compile('\\b[A-Z]{2}\\d{6,9}\\b')
    };

    private static final List<String> LABELS = new List<String>{
        'EMAIL', 'PHONE', 'SSN', 'HEALTHCARD'
    };

    /**
     * Replaces each PII match with a stable token. The same value appearing
     * twice gets the same token, so the model can still reason about "the same
     * person" without ever seeing who it is.
     */
    public static MaskResult mask(String input) {
        MaskResult result = new MaskResult();
        if (String.isBlank(input)) {
            result.maskedText = input;
            return result;
        }

        String working = input;
        Map<String, String> originalToToken = new Map<String, String>();

        for (Integer i = 0; i < PATTERNS.size(); i++) {
            Matcher m = PATTERNS[i].matcher(working);
            Integer counter = 1;
            List<String> rebuilt = new List<String>();
            Integer last = 0;

            while (m.find()) {
                String found = m.group();
                String token = originalToToken.get(found);
                if (token == null) {
                    token = '[' + LABELS[i] + '_' + counter + ']';
                    counter++;
                    originalToToken.put(found, token);
                }
                rebuilt.add(working.substring(last, m.start()));
                rebuilt.add(token);
                last = m.end();
            }
            rebuilt.add(working.substring(last));
            working = String.join(rebuilt, '');
        }

        result.maskedText = working;
        result.maskedCount = originalToToken.size();
        return result;
    }
}
