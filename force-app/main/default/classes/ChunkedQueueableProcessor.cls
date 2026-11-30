/**
 * Base ChunkedQueueableProcessor class providing common batch processing functionality for queueable implementations
 * Features:
 * - Configurable chunk size for processing batches
 * - Retry mechanism with configurable max retries
 * - Fail-fast option for invalid records
 * - Built-in finalizer support for restart/retry logic
 * 
 * Extend this class to create specialized batch processors with consistent behavior
 */
public abstract class ChunkedQueueableProcessor implements System.Queueable, Database.AllowsCallouts {

    protected Integer chunkSize = 50;
    protected Integer maxRetries = 5;
    protected Integer attemptCount = 1;
    protected Integer delayMinutes = 0;
    protected Boolean failFast = false;
    @TestVisible private final RetryFinalizer finalizer = new RetryFinalizer(this);
    private Boolean hasStarted = false;
    // Tracks SObject IDs already handled in previous chunks of this same re-enqueued instance,
    // so that getRecordsToProcess() results are filtered on restart continuations.
    // Not final: inline initializers don't run after Apex deserializes a re-enqueued queueable.
    private Set<Id> sObjectProcessedIds;

    private Set<Id> getProcessedIds() {
        if (sObjectProcessedIds == null) sObjectProcessedIds = new Set<Id>();
        return sObjectProcessedIds;
    }

    // Static tracking for test assertions
    public static List<Object> lastFailedRecords = new List<Object>();
    
    /**
     * Override this method to process a single record from the batch
     * @param record The record to process
     * @return True if processing was successful, false otherwise
     */
    protected abstract Boolean processRecord(Object record);
    
    /**
     * Override this method to validate a single record before processing
     * @param record The record to validate
     * @return Validation message or null if valid
     */
    protected abstract String validateRecord(Object record);
    
    /**
     * Override this method to get a list of records to process
     * @return The list of records to process
     */
    protected abstract List<Object> getRecordsToProcess();

    protected virtual void onStart() {
        // Optional hook for subclasses to run one-time initialization before the first chunk
    }

    protected virtual void postProcessing(List<Object> processedRecords) {
        // Optional hook for subclasses to implement post-processing logic
    }

    /**
     * Override this method to handle records that failed validation (e.g. persist their failure state)
     * @param invalidRecords Records that failed validateRecord
     */
    protected virtual void postValidationFailures(List<Object> invalidRecords) {
        // Optional hook for subclasses to persist validation failure state
    }

    /**
     * Override this method to handle records whose processRecord returned false (i.e. records queued for retry).
     * Runs once per chunk, before the finalizer decides whether to re-enqueue, so subclasses can persist
     * failure state (status, error details) on records that are still going to be retried.
     * @param failedRecords Records for which processRecord returned false
     */
    protected virtual void postProcessingFailures(List<Object> failedRecords) {
        // Optional hook for subclasses to persist processing failure state on retried records
    }
    
    /**
     * Override this method to create a new instance of this class with the provided parameters
     * @param failedRecords Records that failed processing and need retry
     * @param nextAttempt The next attempt count
     * @param maxRetries The maximum number of retries
     * @param chunkSize The chunk size for processing
     * @return A new instance of this class
     */
    protected abstract ChunkedQueueableProcessor createNew(List<Object> failedRecords, Integer nextAttempt, Integer maxRetries, Integer chunkSize);


    /**
     * Override this method to handle records that have exhausted all retry attempts
     * @param failedRecords Map of failed records to their last exception
     */
    protected virtual void onMaxRetriesReached(Map<Object, Exception> failedRecords) {
        // Optional hook for subclasses to implement custom logic when max retries are exhausted
    }

    /**
     * Sets the chunk size for batch processing
     * @param newChunkSize The new chunk size
     * @return This instance for method chaining
     */
    public ChunkedQueueableProcessor setChunkSize(Integer newChunkSize) {
        if (newChunkSize != null && newChunkSize > 0) this.chunkSize = newChunkSize;
        return this;
    }

    /**
     * Sets the maximum number of retry attempts
     * @param newMax The new maximum retry count
     * @return This instance for method chaining
     */
    public ChunkedQueueableProcessor setMaxRetries(Integer newMax) {
        if (newMax != null && newMax >= 0) this.maxRetries = newMax;
        return this;
    }

    /**
     * Sets the delay in minutes before retrying failed records
     * @param minutes The delay in minutes (0 for no delay)
     * @return This instance for method chaining
     */
    public ChunkedQueueableProcessor setDelayMinutes(Integer minutes) {
        if (minutes != null && minutes >= 0) this.delayMinutes = minutes;
        return this;
    }

    /**
     * Sets whether invalid records should cause immediate failure (true) or be collected for retry (false)
     * @param enabled Whether to enable fail-fast behavior
     * @return This instance for method chaining
     */
    public ChunkedQueueableProcessor setFailFast(Boolean enabled) {
        this.failFast = enabled == true; // normalize null to false
        return this;
    }

    // Implements the batch processing logic using the template method pattern
    public void execute(System.QueueableContext qc) {
        System.attachFinalizer(finalizer);
        executeChunk();
    }

    @TestVisible
    private void executeChunk() {
        // Reset static tracking for test visibility
        lastFailedRecords.clear();

        if (!hasStarted) {
            onStart();
            hasStarted = true;
        }

        Logger.debug('Starting ' + this.toString() + ' attempt ' + this.attemptCount +
                    ' of ' + this.maxRetries + ' with chunk size ' + this.chunkSize);
        
        List<Object> records = getRecordsToProcess();
        if (records == null || records.isEmpty()) {
            this.finalizer.shouldRestart = false;
            return;
        }

        // On restart continuations, skip records already processed in a prior chunk.
        // Works for any SObject-based subclass without requiring subclass changes.
        if (!getProcessedIds().isEmpty()) {
            List<Object> remaining = new List<Object>();
            for (Object rec : records) {
                Id recId = rec instanceof SObject ? ((SObject) rec).Id : null;
                if (recId == null || !getProcessedIds().contains(recId)) {
                    remaining.add(rec);
                }
            }
            records = remaining;
            if (records.isEmpty()) {
                this.finalizer.shouldRestart = false;
                return;
            }
        }
        
        // Assume we will restart until we prove there's nothing left
        this.finalizer.shouldRestart = true;
        
        Integer processedCount = 0;
        List<Object> processedRecords = new List<Object>();
        List<Object> invalidRecords = new List<Object>();
        List<Object> failedRecords = new List<Object>();
        while (!records.isEmpty() && processedCount < this.chunkSize) {
            // Logger.debug('Processing record ' + (processedCount + 1) + ' of ' + records.size() + ' in current batch');
            Object record = records.remove(0);
            this.finalizer.currentRecord = record;
            processedCount++;
            if (record instanceof SObject) {
                Id recId = ((SObject) record).Id;
                if (recId != null) getProcessedIds().add(recId);
            }
            
            try {
                //validate record
                String validationMessage = validateRecord(record);
                if (validationMessage != null) {
                    // Validation failures are permanent - log but don't retry      
                    // set currentRecord to null to avoid retrying
                    this.finalizer.currentRecord = null;
                    invalidRecords.add(record);
                    String errorMsg = 'Validation Exception: ' + validationMessage;
                    this.finalizer.handleError(new ChunkedQueueableProcessorException(errorMsg));
                    continue;
                }
                
                // Process record
                if (!processRecord(record)) {
                    String errorMsg = 'Failed to process record: ' + record;
                    failedRecords.add(record);
                    this.finalizer.handleError(new ChunkedQueueableProcessorException(errorMsg));
                } else {
                    processedRecords.add(record);
                }
            } catch (Exception ex) {
                this.handleError(ex);
            }
        }
        this.finalizer.currentRecord = null;
        
        if(!invalidRecords.isEmpty()) {
            try {
                postValidationFailures(invalidRecords);
            } catch (Exception ex) {
                this.handleError(ex);
            }
        }

        if(!failedRecords.isEmpty()) {
            try {
                // Records here are already registered with the finalizer for retry; this hook only
                // gives subclasses a chance to persist their failure state before that happens.
                postProcessingFailures(failedRecords);
            } catch (Exception ex) {
                this.handleError(ex);
            }
        }

        if(!processedRecords.isEmpty()) {
            try {
                postProcessing(processedRecords);
            } catch (Exception ex) {
                for (Object rec : processedRecords) {
                    this.finalizer.currentRecord = rec;
                    this.handleError(ex);
                }
                this.finalizer.currentRecord = null;
            }
        }
        
        // Update restart flag based on whether there are more records to process
        this.finalizer.shouldRestart = !records.isEmpty();
        Logger.saveLog();
    }

    private virtual void handleError(Exception ex) {
        if (failFast && !Test.isRunningTest()) {
            throw ex;
        }
        this.finalizer.handleError(ex);
    }

    public class RetryFinalizer extends QueuableFinalizer {
        // Records can be mutated by postProcessingFailures after registration. Do not use
        // mutable SObjects (or request wrappers) as map keys until the attempt is complete.
        @TestVisible private List<RecordFailure> recordFailures = new List<RecordFailure>();
        public Object currentRecord;
        
        public RetryFinalizer(ChunkedQueueableProcessor queueableInstance) {
            super(queueableInstance);
        }
        
        public override void execute(System.FinalizerContext fc) {
            // The base logs unhandled exceptions after scheduling. Register the current
            // record first so it is included in either the continuation or final retry.
            if (fc?.getResult() == System.ParentJobResult.UNHANDLED_EXCEPTION) {
                registerFailure(fc.getException());
                this.currentRecord = null;
            }
            ChunkedQueueableProcessor retryBatch = prepareNextBatch();
            if (retryBatch != null && !this.shouldRestart) {
                if (retryBatch.delayMinutes > 0) {
                    System.enqueueJob(retryBatch, retryBatch.delayMinutes);
                } else {
                    System.enqueueJob(retryBatch);
                }
            }
            super.execute(fc);
        }

        @TestVisible
        private ChunkedQueueableProcessor prepareNextBatch() {
            ChunkedQueueableProcessor previousBatch = (ChunkedQueueableProcessor)this.queueableApexInstance;
            if (this.shouldRestart) {
                // The attached finalizer and the finalizer inside its queueable snapshot
                // are separate serialized instances. Copy explicitly before the base
                // finalizer enqueues that snapshot, rather than losing earlier failures.
                previousBatch.finalizer.recordFailures = this.recordFailures.clone();
                return previousBatch;
            }

            Map<Object, Exception> failedRecordExceptions = new Map<Object, Exception>();
            for (RecordFailure failure : this.recordFailures) {
                failedRecordExceptions.put(failure.record, failure.error);
            }
            Logger.debug('Failed records in finalizer: ' + failedRecordExceptions.keySet());
            for (Exception ex : failedRecordExceptions.values()) {
                Logger.error('Exception during processing: ' + ex.getMessage()).setExceptionDetails(ex);
            }
            ChunkedQueueableProcessor retryBatch;
            // Retry logic for failed records
            if (!failedRecordExceptions.isEmpty()) {
                if (previousBatch.attemptCount < previousBatch.maxRetries) {
                    Integer nextAttempt = previousBatch.attemptCount + 1;
                    
                    // Create a new instance for retry
                    retryBatch = previousBatch.createNew(
                        new List<Object>(failedRecordExceptions.keySet()),
                        nextAttempt,
                        previousBatch.maxRetries,
                        previousBatch.chunkSize
                    );

                    // createNew() only carries the attempt, the retry ceiling and the chunk size, so
                    // everything else on the batch resets to its field default on the way through -
                    // and the retry that this new instance goes on to schedule reads its OWN config,
                    // not the one the caller set. Left alone, a configured delay therefore survives
                    // exactly one retry: attempt 2 waits, attempts 3..n fire back to back seconds
                    // apart, collapsing a 5-attempt 1-minute budget from five minutes to about ninety
                    // seconds. That is not a tuning detail where a retry exists to outwait work
                    // happening in another transaction - see LiquidInventorySyncContactsQue, which
                    // waits on a lead conversion. Carrying the settings forward here fixes it for
                    // every subclass at once rather than asking each createNew() to remember.
                    retryBatch.setDelayMinutes(previousBatch.delayMinutes);
                    retryBatch.setFailFast(previousBatch.failFast);
                    
                    Logger.debug('Retrying failed records (attempt ' + nextAttempt + ' of ' + previousBatch.maxRetries + ') with ' + previousBatch.delayMinutes + ' minute delay');
                } else {
                    Logger.debug('Max retries reached (' + previousBatch.maxRetries + '). No further retry. Failed records: ' + failedRecordExceptions.keySet());
                    previousBatch.onMaxRetriesReached(failedRecordExceptions);
                }
                
                this.recordFailures.clear();
            }
            return retryBatch;
        }
        
        protected override void handleError(Exception ex) {
            registerFailure(ex);
            super.handleError(ex);
        }

        private void registerFailure(Exception ex) {
            if (this.currentRecord != null) {
                this.recordFailures.add(new RecordFailure(this.currentRecord, ex));
                ChunkedQueueableProcessor.lastFailedRecords.add(this.currentRecord);
            }
        }
    }

    private class RecordFailure {
        private Object record;
        private Exception error;

        private RecordFailure(Object record, Exception error) {
            this.record = record;
            this.error = error;
        }
    }
    
    public class ChunkedQueueableProcessorException extends Exception {}
}
