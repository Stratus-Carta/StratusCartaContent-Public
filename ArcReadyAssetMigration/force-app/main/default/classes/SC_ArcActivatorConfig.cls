/**
 * ARC Activator settings for one run.
 *
 * Reads the SC_Arc_Activator_Setting__mdt record named Default, applies the optional per-run overrides from the
 * run script and clamps every value to a safe range. Null or out-of-range values fall back to the tested defaults.
 * Settings are not progress state: the worker carries them, all progress lives in the ledger.
 */
public with sharing class SC_ArcActivatorConfig {
    public static final String OUTPUT_QUOTE = 'Quote';
    public static final String OUTPUT_ORDER = 'Order';

    public static final Integer DEFAULT_MAX_WORKERS = 20;
    public static final Integer MIN_MAX_WORKERS = 1;
    public static final Integer MAX_MAX_WORKERS = 50;

    public static final Integer DEFAULT_PHASE1_CHUNK = 10;
    public static final Integer MIN_PHASE1_CHUNK = 1;
    public static final Integer MAX_PHASE1_CHUNK = 20;

    public static final Integer DEFAULT_PHASE2_CHUNK = 20;
    public static final Integer MIN_PHASE2_CHUNK = 1;
    public static final Integer MAX_PHASE2_CHUNK = 50;

    public static final Integer DEFAULT_WAIT_TIMEOUT = 30;
    public static final Integer MIN_WAIT_TIMEOUT = 5;
    public static final Integer MAX_WAIT_TIMEOUT = 240;

    public static final Integer DEFAULT_MAX_ATTEMPTS = 3;
    public static final Integer MIN_MAX_ATTEMPTS = 1;
    public static final Integer MAX_MAX_ATTEMPTS = 5;

    public Integer maxWorkers { get; private set; }
    public Integer phase1Chunk { get; private set; }
    public Integer phase2Chunk { get; private set; }
    public Integer waitTimeoutMinutes { get; private set; }
    public Integer maxAttempts { get; private set; }
    public String amendOutputType { get; private set; }

    /** Lets tests replace the custom metadata record. */
    @TestVisible
    private static SC_Arc_Activator_Setting__mdt settingOverride;

    /** Settings from custom metadata only. */
    public static SC_ArcActivatorConfig load() {
        return load(null, null, null);
    }

    /**
     * Settings from custom metadata, with optional per-run overrides (null = use the setting).
     * @param phase1Chunk root assets amended per worker link
     * @param phase2Chunk orders submitted per worker link
     * @param maxWorkers  account workers running at the same time
     */
    public static SC_ArcActivatorConfig load(Integer phase1Chunk, Integer phase2Chunk, Integer maxWorkers) {
        SC_Arc_Activator_Setting__mdt setting = settingOverride != null
            ? settingOverride
            : SC_Arc_Activator_Setting__mdt.getInstance('Default');
        if (setting == null) {
            setting = new SC_Arc_Activator_Setting__mdt();
        }
        SC_ArcActivatorConfig config = new SC_ArcActivatorConfig();
        config.maxWorkers = clamp(
            firstNonNull(maxWorkers, setting.Max_Concurrent_Workers__c),
            DEFAULT_MAX_WORKERS, MIN_MAX_WORKERS, MAX_MAX_WORKERS
        );
        config.phase1Chunk = clamp(
            firstNonNull(phase1Chunk, setting.Phase_1_Chunk_Size__c),
            DEFAULT_PHASE1_CHUNK, MIN_PHASE1_CHUNK, MAX_PHASE1_CHUNK
        );
        config.phase2Chunk = clamp(
            firstNonNull(phase2Chunk, setting.Phase_2_Chunk_Size__c),
            DEFAULT_PHASE2_CHUNK, MIN_PHASE2_CHUNK, MAX_PHASE2_CHUNK
        );
        config.waitTimeoutMinutes = clamp(
            setting.Wait_Timeout_Minutes__c, DEFAULT_WAIT_TIMEOUT, MIN_WAIT_TIMEOUT, MAX_WAIT_TIMEOUT
        );
        config.maxAttempts = clamp(setting.Max_Attempts__c, DEFAULT_MAX_ATTEMPTS, MIN_MAX_ATTEMPTS, MAX_MAX_ATTEMPTS);
        config.amendOutputType = setting.Amend_Output_Type__c == OUTPUT_QUOTE ? OUTPUT_QUOTE : OUTPUT_ORDER;
        return config;
    }

    /** Clamps a value into [minValue, maxValue]; null falls back to the default. */
    @TestVisible
    private static Integer clamp(Decimal value, Integer defaultValue, Integer minValue, Integer maxValue) {
        if (value == null) {
            return defaultValue;
        }
        Integer intValue = value.intValue();
        return Math.max(minValue, Math.min(maxValue, intValue));
    }

    private static Decimal firstNonNull(Integer runValue, Decimal settingValue) {
        return runValue != null ? Decimal.valueOf(runValue) : settingValue;
    }

    public override String toString() {
        return 'maxWorkers=' + maxWorkers + ', phase1Chunk=' + phase1Chunk + ', phase2Chunk=' + phase2Chunk +
            ', waitTimeoutMinutes=' + waitTimeoutMinutes + ', maxAttempts=' + maxAttempts +
            ', amendOutputType=' + amendOutputType;
    }
}
