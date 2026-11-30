@isTest
private class ChunkedQueueableProcessorTest {
    // Static variables to track state across test instances
    public static List<Object> staticValidationFailures = new List<Object>();
    public static List<Object> staticProcessedRecords = new List<Object>();
    // Static tracking for test assertions
    public static Boolean staticPostProcessingCalled = false;
    public static Integer staticPostProcessedCount = 0;
    public static Boolean staticPostProcessingExceptionThrown = false;
    public static Boolean staticMaxRetriesReachedCalled = false;
    public static List<Object> staticMaxRetriesFailedRecords;
    public static Boolean staticPostProcessingFailuresCalled = false;
    public static List<Object> staticPostProcessingFailureRecords = new List<Object>();
    // The instance the finalizer built for the retry, so a test can inspect what it was configured with.
    public static MockQueueableProcessor staticLastRetryBatch;
    
    // Mock implementation for testing
    private virtual class MockQueueableProcessor extends ChunkedQueueableProcessor {
        public List<Object> recordsToProcess;
        public List<Object> processedRecords = new List<Object>();
        public List<Object> validationFailures = new List<Object>();
        public Map<Object, Integer> processAttempts = new Map<Object, Integer>();
        public Boolean shouldFailProcessing = false;
        public Boolean shouldThrowException = false;
        public String validationErrorMessage;
        private Boolean hasReturnedRecords = false;
        
        public MockQueueableProcessor(List<Object> records) {
            this.recordsToProcess = records != null ? records : new List<Object>();
        }
        
        // Getters for testing protected variables
        public Integer getChunkSize() { return this.chunkSize; }
        public Integer getMaxRetries() { return this.maxRetries; }
        public Integer getDelayMinutes() { return this.delayMinutes; }
        public Boolean getFailFast() { return this.failFast; }
        
        protected override Boolean processRecord(Object record) {
            // Mark that we've started processing to prevent re-enqueueing after this execution
            hasReturnedRecords = true;
            
            Integer attempts = processAttempts.containsKey(record) ? processAttempts.get(record) + 1 : 1;
            processAttempts.put(record, attempts);
            
            if (shouldThrowException) {
                throw new ChunkedQueueableProcessorException('Simulated processing exception');
            }
            
            if (shouldFailProcessing) {
                return false;
            }
            
            processedRecords.add(record);
            staticProcessedRecords.add(record); // Track in static variable for test assertions
            return true;
        }
        
        protected override String validateRecord(Object record) {
            if (validationErrorMessage != null && String.valueOf(record).startsWith('INVALID')) {
                validationFailures.add(record);
                staticValidationFailures.add(record); // Track in static variable for test assertions
                return validationErrorMessage;
            }
            return null;
        }
        
        protected override List<Object> getRecordsToProcess() {
            // After first queueable execution, return empty to prevent infinite chaining
            // Return a clone so base class can modify it
            if (hasReturnedRecords) {
                return new List<Object>();
            }
            return this.recordsToProcess.clone();
        }
        
        protected virtual override ChunkedQueueableProcessor createNew(
            List<Object> failedRecords, 
            Integer nextAttempt, 
            Integer maxRetries, 
            Integer chunkSize
        ) {
            MockQueueableProcessor newInstance = new MockQueueableProcessor(failedRecords);
            newInstance.attemptCount = nextAttempt;
            newInstance.maxRetries = maxRetries;
            newInstance.chunkSize = chunkSize;
            newInstance.shouldFailProcessing = this.shouldFailProcessing;
            newInstance.shouldThrowException = this.shouldThrowException;
            // Deliberately does NOT carry delayMinutes or failFast - it mirrors every real
            // createNew() in the codebase, which is the point of testRetryBatchInheritsDelayAndFailFast.
            staticLastRetryBatch = newInstance;
            return newInstance;
        }
    }
    
    @isTest
    static void testSuccessfulProcessing() {
        // Arrange
        staticProcessedRecords.clear();
        List<Object> testRecords = new List<Object>{ 'Record1', 'Record2', 'Record3' };
        MockQueueableProcessor processor = new MockQueueableProcessor(testRecords);
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(3, staticProcessedRecords.size(), 'All records should be processed');
        System.assert(staticProcessedRecords.contains('Record1'), 'Record1 should be processed');
        System.assert(staticProcessedRecords.contains('Record2'), 'Record2 should be processed');
        System.assert(staticProcessedRecords.contains('Record3'), 'Record3 should be processed');
    }
    
    @isTest
    static void testChunkSizeLimit() {
        // Arrange
        staticProcessedRecords.clear();
        List<Object> testRecords = new List<Object>();
        for (Integer i = 0; i < 100; i++) {
            testRecords.add('Record' + i);
        }
        MockQueueableProcessor processor = new MockQueueableProcessor(testRecords);
        processor.setChunkSize(10);
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(10, staticProcessedRecords.size(), 'Only chunk size records should be processed');
    }
    
    @isTest
    static void testValidationFailure() {
        // Arrange
        staticProcessedRecords.clear();
        staticValidationFailures.clear();
        ChunkedQueueableProcessor.lastFailedRecords.clear();
        List<Object> testRecords = new List<Object>{ 'INVALID1', 'Record2', 'INVALID2' };
        MockQueueableProcessor processor = new MockQueueableProcessor(testRecords);
        processor.validationErrorMessage = 'Invalid record format';
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(1, staticProcessedRecords.size(), 'Only valid record should be processed');
        System.assert(staticProcessedRecords.contains('Record2'), 'Valid record should be processed');
        System.assertEquals(2, staticValidationFailures.size(), 'Invalid records should be tracked');
    }
    
    @isTest
    static void testProcessingFailureWithRetry() {
        // Arrange
        staticProcessedRecords.clear();
        ChunkedQueueableProcessor.lastFailedRecords.clear();
        List<Object> testRecords = new List<Object>{ 'Record1', 'Record2' };
        MockQueueableProcessor processor = new MockQueueableProcessor(testRecords);
        processor.shouldFailProcessing = true;
        processor.setMaxRetries(2);
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(0, staticProcessedRecords.size(), 'No records should be processed successfully');
        System.assertEquals(2, ChunkedQueueableProcessor.lastFailedRecords.size(), 'All records should fail');
    }
    
    @isTest
    static void testExceptionHandling() {
        // Arrange
        staticProcessedRecords.clear();
        ChunkedQueueableProcessor.lastFailedRecords.clear();
        List<Object> testRecords = new List<Object>{ 'Record1', 'Record2' };
        MockQueueableProcessor processor = new MockQueueableProcessor(testRecords);
        processor.shouldThrowException = true;
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(0, staticProcessedRecords.size(), 'No records should be processed due to exception');
        System.assertEquals(2, ChunkedQueueableProcessor.lastFailedRecords.size(), 'Exception records should be tracked');
    }
    
    @isTest
    static void testFailFastBehavior() {
        // Arrange
        ChunkedQueueableProcessor.lastFailedRecords.clear();
        List<Object> testRecords = new List<Object>{ 'Record1' };
        MockQueueableProcessor processor = new MockQueueableProcessor(testRecords);
        processor.setFailFast(true);
        processor.shouldThrowException = true;
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        // In test context, exceptions in queueables are caught by the framework
        // With fail-fast enabled and an exception, no records should be processed
        System.assertEquals(0, staticProcessedRecords.size(), 'No records should be processed with fail-fast exception');
        System.assertEquals(1, ChunkedQueueableProcessor.lastFailedRecords.size(), 'Failed record should be tracked');
    }
    
    @isTest
    static void testSetChunkSize() {
        // Arrange & Act
        MockQueueableProcessor processor = new MockQueueableProcessor(new List<Object>());
        processor.setChunkSize(25);
        
        // Assert
        System.assertEquals(25, processor.getChunkSize(), 'Chunk size should be updated');
        
        // Test invalid values
        processor.setChunkSize(null);
        System.assertEquals(25, processor.getChunkSize(), 'Null should not change chunk size');
        
        processor.setChunkSize(-5);
        System.assertEquals(25, processor.getChunkSize(), 'Negative value should not change chunk size');
    }
    
    @isTest
    static void testSetMaxRetries() {
        // Arrange & Act
        MockQueueableProcessor processor = new MockQueueableProcessor(new List<Object>());
        processor.setMaxRetries(10);
        
        // Assert
        System.assertEquals(10, processor.getMaxRetries(), 'Max retries should be updated');
        
        // Test invalid values
        processor.setMaxRetries(null);
        System.assertEquals(10, processor.getMaxRetries(), 'Null should not change max retries');
        
        // Test zero retries (valid)
        processor.setMaxRetries(0);
        System.assertEquals(0, processor.getMaxRetries(), 'Zero retries should be allowed');
    }
    
    @isTest
    static void testSetDelayMinutes() {
        // Arrange & Act
        MockQueueableProcessor processor = new MockQueueableProcessor(new List<Object>());
        processor.setDelayMinutes(5);
        
        // Assert
        System.assertEquals(5, processor.getDelayMinutes(), 'Delay minutes should be updated');
        
        // Test invalid values
        processor.setDelayMinutes(null);
        System.assertEquals(5, processor.getDelayMinutes(), 'Null should not change delay');
        
        processor.setDelayMinutes(-1);
        System.assertEquals(5, processor.getDelayMinutes(), 'Negative value should not change delay');
    }
    
    @isTest
    static void testMethodChaining() {
        // Arrange & Act
        MockQueueableProcessor processor = new MockQueueableProcessor(new List<Object>());
        processor.setChunkSize(30)
            .setMaxRetries(3)
            .setDelayMinutes(2)
            .setFailFast(true);
        
        // Assert
        System.assertEquals(30, processor.getChunkSize(), 'Chunk size should be set');
        System.assertEquals(3, processor.getMaxRetries(), 'Max retries should be set');
        System.assertEquals(2, processor.getDelayMinutes(), 'Delay should be set');
        System.assertEquals(true, processor.getFailFast(), 'Fail fast should be set');
    }
    
    @isTest
    static void testEmptyRecordList() {
        // Arrange
        MockQueueableProcessor processor = new MockQueueableProcessor(new List<Object>());
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(0, processor.processedRecords.size(), 'No records should be processed');
    }
    
    @isTest
    static void testNullRecordList() {
        // Arrange
        MockQueueableProcessor processor = new MockQueueableProcessor(null);
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(0, processor.processedRecords.size(), 'No records should be processed');
    }
    
    @isTest
    static void testPostProcessingHook() {
        // Arrange
        staticProcessedRecords.clear();
        staticPostProcessingCalled = false;
        staticPostProcessedCount = 0;
        MockQueueableProcessorWithPostProcessing processor = new MockQueueableProcessorWithPostProcessing(
            new List<Object>{ 'Record1', 'Record2' }
        );
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assertEquals(2, staticProcessedRecords.size(), 'Both records should be processed first');
        System.assert(staticPostProcessingCalled, 'Post processing should be called');
        System.assertEquals(2, staticPostProcessedCount, 'All successful records should be passed to post processing');
    }
    
    @isTest
    static void testPostProcessingWithException() {
        // Arrange
        staticPostProcessingCalled = false;
        staticPostProcessingExceptionThrown = false;
        ChunkedQueueableProcessor.lastFailedRecords.clear();
        MockQueueableProcessorWithPostProcessing processor = new MockQueueableProcessorWithPostProcessing(
            new List<Object>{ 'Record1' }
        );
        processor.shouldThrowInPostProcessing = true;
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assert(staticPostProcessingCalled, 'Post processing should be called');
        System.assert(staticPostProcessingExceptionThrown, 'Exception should have been thrown');
    }
    
    @isTest
    static void testOnMaxRetriesReachedHook() {
        // Arrange
        staticMaxRetriesReachedCalled = false;
        staticMaxRetriesFailedRecords = null;
        MockQueueableProcessorWithMaxRetriesHook processor = new MockQueueableProcessorWithMaxRetriesHook(
            new List<Object>{ 'Record1' }
        );
        processor.shouldFailProcessing = true;
        processor.setMaxRetries(0); // Set to 0 so it fails immediately without needing retry
        
        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();
        
        // Assert
        System.assert(staticMaxRetriesReachedCalled, 'Max retries hook should be called');
        System.assertEquals(1, staticMaxRetriesFailedRecords.size(), 'Failed records should be passed to hook');
    }
    
    @isTest
    static void testPostProcessingFailuresHookRunsForRetriedRecords() {
        // Arrange
        staticProcessedRecords.clear();
        staticPostProcessingCalled = false;
        staticPostProcessingFailuresCalled = false;
        staticPostProcessingFailureRecords.clear();
        ChunkedQueueableProcessor.lastFailedRecords.clear();
        MockQueueableProcessorWithPostProcessing processor = new MockQueueableProcessorWithPostProcessing(
            new List<Object>{ 'Record1', 'Record2' }
        );
        processor.shouldFailProcessing = true;
        processor.setMaxRetries(0); // No retry enqueue, so the hook is asserted for a single execution

        // Act
        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();

        // Assert
        System.assertEquals(0, staticProcessedRecords.size(), 'No records should be processed successfully');
        System.assertEquals(false, staticPostProcessingCalled, 'postProcessing should not run when every record fails');
        System.assert(staticPostProcessingFailuresCalled, 'postProcessingFailures should run for retried records');
        System.assertEquals(2, staticPostProcessingFailureRecords.size(), 'Both failed records should reach postProcessingFailures');
        System.assertEquals(2, ChunkedQueueableProcessor.lastFailedRecords.size(), 'Failed records should still be registered with the finalizer for retry');
    }

    // Helper classes for post-processing and max retries testing
    private class MockQueueableProcessorWithPostProcessing extends MockQueueableProcessor {
        public Boolean postProcessingCalled = false;
        public Integer postProcessedCount = 0;
        public Boolean shouldThrowInPostProcessing = false;
        
        public MockQueueableProcessorWithPostProcessing(List<Object> records) {
            super(records);
        }
        
        protected override void postProcessingFailures(List<Object> failedRecords) {
            staticPostProcessingFailuresCalled = true;
            staticPostProcessingFailureRecords.addAll(failedRecords);
        }

        protected override void postProcessing(List<Object> processedRecords) {
            postProcessingCalled = true;
            postProcessedCount = processedRecords.size();
            staticPostProcessingCalled = true;
            staticPostProcessedCount = processedRecords.size();
            
            if (shouldThrowInPostProcessing) {
                staticPostProcessingExceptionThrown = true;
                throw new ChunkedQueueableProcessorException('Post processing failed');
            }
        }
        
        protected override ChunkedQueueableProcessor createNew(
            List<Object> failedRecords, 
            Integer nextAttempt, 
            Integer maxRetries, 
            Integer chunkSize
        ) {
            MockQueueableProcessorWithPostProcessing newInstance = 
                new MockQueueableProcessorWithPostProcessing(failedRecords);
            newInstance.attemptCount = nextAttempt;
            newInstance.maxRetries = maxRetries;
            newInstance.chunkSize = chunkSize;
            newInstance.shouldFailProcessing = this.shouldFailProcessing;
            newInstance.shouldThrowInPostProcessing = this.shouldThrowInPostProcessing;
            return newInstance;
        }
    }
    
    private class MockQueueableProcessorWithMaxRetriesHook extends MockQueueableProcessor {
        public Boolean maxRetriesReachedCalled = false;
        public List<Object> maxRetriesFailedRecords;
        
        public MockQueueableProcessorWithMaxRetriesHook(List<Object> records) {
            super(records);
        }
        
        protected override void onMaxRetriesReached(Map<Object, Exception> failedRecords) {
            maxRetriesReachedCalled = true;
            maxRetriesFailedRecords = new List<Object>(failedRecords.keySet());
            staticMaxRetriesReachedCalled = true;
            staticMaxRetriesFailedRecords = new List<Object>(failedRecords.keySet());
        }
        
        protected override ChunkedQueueableProcessor createNew(
            List<Object> failedRecords, 
            Integer nextAttempt, 
            Integer maxRetries, 
            Integer chunkSize
        ) {
            MockQueueableProcessorWithMaxRetriesHook newInstance = 
                new MockQueueableProcessorWithMaxRetriesHook(failedRecords);
            newInstance.attemptCount = nextAttempt;
            newInstance.maxRetries = maxRetries;
            newInstance.chunkSize = chunkSize;
            newInstance.shouldFailProcessing = this.shouldFailProcessing;
            return newInstance;
        }
    }

    private static Map<String, Integer> chunkAttempts = new Map<String, Integer>();
    private static Map<Object, Exception> exhaustedChunkFailures;
    private static Integer retryBatchesCreated = 0;

    private class ContinuationProcessor extends ChunkedQueueableProcessor {
        private List<Object> records;
        private Boolean queryRecords;
        private Boolean recoverOnRetry = false;

        private ContinuationProcessor(List<Object> records, Boolean queryRecords) {
            this.records = records;
            this.queryRecords = queryRecords;
        }

        protected override List<Object> getRecordsToProcess() {
            // SObject queries return a fresh list; request processors return their backing list.
            return queryRecords ? records.clone() : records;
        }

        protected override String validateRecord(Object record) {
            return recordName(record).startsWith('Invalid') ? 'Permanent failure' : null;
        }

        protected override Boolean processRecord(Object record) {
            String name = recordName(record);
            Integer count = chunkAttempts.containsKey(name) ? chunkAttempts.get(name) : 0;
            chunkAttempts.put(name, count + 1);
            if (recoverOnRetry && attemptCount > 1) return true;
            if (name.startsWith('Throw')) {
                throw new ChunkedQueueableProcessorException('Transient exception');
            }
            return !name.startsWith('Fail');
        }

        protected override void postProcessingFailures(List<Object> failedRecords) {
            for (Object record : failedRecords) {
                if (record instanceof Account) {
                    ((Account) record).Description = 'Failure state persisted after registration';
                }
            }
        }

        protected override void onMaxRetriesReached(Map<Object, Exception> failedRecords) {
            exhaustedChunkFailures = failedRecords;
        }

        protected override ChunkedQueueableProcessor createNew(
            List<Object> failedRecords, Integer nextAttempt, Integer maxRetries, Integer chunkSize
        ) {
            retryBatchesCreated++;
            ContinuationProcessor retry = new ContinuationProcessor(failedRecords, queryRecords);
            retry.attemptCount = nextAttempt;
            retry.maxRetries = maxRetries;
            retry.chunkSize = chunkSize;
            retry.recoverOnRetry = recoverOnRetry;
            return retry;
        }

        private Integer getAttemptCount() { return attemptCount; }
        private Integer getDelayMinutes() { return delayMinutes; }
        private Boolean getFailFast() { return failFast; }
        private Integer getChunkSize() { return chunkSize; }
        private Integer getMaxRetries() { return maxRetries; }
    }

    private static String recordName(Object record) {
        return record instanceof Account ? ((Account) record).Name : String.valueOf(record);
    }

    private static ContinuationProcessor finishDetachedChunk(ContinuationProcessor processor) {
        ChunkedQueueableProcessor batch = processor;
        batch.executeChunk();
        // Model the serialization boundary explicitly: the executing finalizer's mutations
        // are not present in the finalizer embedded in the queueable it will enqueue.
        ChunkedQueueableProcessor.RetryFinalizer attached =
            new ChunkedQueueableProcessor.RetryFinalizer(batch);
        attached.shouldRestart = batch.finalizer.shouldRestart;
        attached.recordFailures = batch.finalizer.recordFailures.clone();
        batch.finalizer.recordFailures.clear();
        return (ContinuationProcessor) attached.prepareNextBatch();
    }

    @isTest
    static void testRequestFailuresSurviveMultipleContinuationsAndRetries() {
        ContinuationProcessor processor = new ContinuationProcessor(
            new List<Object>{ 'FailEarly', 'Good1', 'ThrowLater', 'Good2', 'Good3' }, false
        );
        processor.setChunkSize(2).setMaxRetries(3).setDelayMinutes(3).setFailFast(true);

        ContinuationProcessor next = finishDetachedChunk(processor);
        Assert.areEqual(processor, next, 'Remaining requests continue the same attempt');
        Assert.areEqual(0, retryBatchesCreated, 'Do not enqueue retry work alongside a continuation');
        next = finishDetachedChunk(next);
        Assert.areEqual(processor, next, 'The second chunk still has remaining work');
        Assert.areEqual(0, retryBatchesCreated, 'Failures wait until the attempt has drained');
        next = finishDetachedChunk(next);

        Assert.areEqual(2, next.records.size(), 'The final successful chunk must retain earlier failures');
        Assert.areEqual(new Set<String>{ 'FailEarly', 'ThrowLater' },
            new Set<String>{ recordName(next.records[0]), recordName(next.records[1]) });
        Assert.areEqual(2, next.getAttemptCount(), 'Continuations do not spend retry attempts');
        Assert.areEqual(3, next.getDelayMinutes());
        Assert.areEqual(true, next.getFailFast());
        Assert.areEqual(2, next.getChunkSize());
        Assert.areEqual(3, next.getMaxRetries());

        next = finishDetachedChunk(next);
        Assert.areEqual(3, next.getAttemptCount());
        Assert.areEqual(3, next.getDelayMinutes(), 'Delay survives subsequent retry construction');
        Assert.areEqual(true, next.getFailFast());
        Assert.isNull(finishDetachedChunk(next), 'The configured final attempt must not enqueue again');
        Assert.areEqual(2, retryBatchesCreated);
        Assert.areEqual(2, exhaustedChunkFailures.size());
        Assert.areEqual(3, chunkAttempts.get('FailEarly'));
        Assert.areEqual(3, chunkAttempts.get('ThrowLater'));
        Assert.areEqual(1, chunkAttempts.get('Good1'));
        Assert.areEqual(1, chunkAttempts.get('Good2'));
        Assert.areEqual(1, chunkAttempts.get('Good3'));
    }

    @isTest
    static void testQueriedSObjectFailuresSurviveMutationAndContinuation() {
        ContinuationProcessor processor = new ContinuationProcessor(new List<Object>{
            new Account(Id = '001000000000001', Name = 'FailEarly'),
            new Account(Id = '001000000000002', Name = 'Good1'),
            new Account(Id = '001000000000003', Name = 'ThrowLater'),
            new Account(Id = '001000000000004', Name = 'InvalidPermanent'),
            new Account(Id = '001000000000005', Name = 'Good2')
        }, true);
        processor.setChunkSize(2).setMaxRetries(2);

        ContinuationProcessor next = finishDetachedChunk(processor);
        Assert.areEqual(processor, next);
        next = finishDetachedChunk(next);
        Assert.areEqual(processor, next);
        next = finishDetachedChunk(next);
        Assert.areEqual(2, next.records.size(), 'Only processing failures are retried');
        Assert.areEqual(2, next.getAttemptCount());
        Assert.isNull(finishDetachedChunk(next));

        Assert.areEqual(1, retryBatchesCreated);
        Assert.areEqual(2, exhaustedChunkFailures.size());
        Assert.areEqual(2, chunkAttempts.get('FailEarly'), 'Retry resets the processed-ID filter');
        Assert.areEqual(2, chunkAttempts.get('ThrowLater'));
        Assert.areEqual(1, chunkAttempts.get('Good1'), 'Query continuations must not replay successes');
        Assert.areEqual(1, chunkAttempts.get('Good2'));
        Assert.isFalse(chunkAttempts.containsKey('InvalidPermanent'));
        for (Object record : exhaustedChunkFailures.keySet()) {
            Assert.isNotNull(exhaustedChunkFailures.get(record),
                'Failure details remain accessible after the SObject is mutated by the failure hook');
            if (recordName(record) == 'FailEarly') {
                Assert.areEqual('Failure state persisted after registration', ((Account) record).Description);
            }
        }
    }

    @isTest
    static void testDisabledRetriesStillDrainRemainingChunks() {
        ContinuationProcessor processor = new ContinuationProcessor(
            new List<Object>{ 'FailEarly', 'Good1', 'Good2' }, false
        );
        processor.setChunkSize(1).setMaxRetries(0);
        ContinuationProcessor next = finishDetachedChunk(processor);
        Assert.isNull(exhaustedChunkFailures, 'Do not abandon remaining work when retries are disabled');
        next = finishDetachedChunk(next);
        Assert.isNull(finishDetachedChunk(next));
        Assert.areEqual(0, retryBatchesCreated);
        Assert.areEqual(1, exhaustedChunkFailures.size(), 'Report the early failure after the last chunk');
        Assert.areEqual(1, chunkAttempts.get('FailEarly'));
        Assert.areEqual(1, chunkAttempts.get('Good1'));
        Assert.areEqual(1, chunkAttempts.get('Good2'));
    }

    @isTest
    static void testSuccessfulRetryChunksDoNotCarryOldFailures() {
        ContinuationProcessor processor = new ContinuationProcessor(
            new List<Object>{ 'Fail1', 'Good1', 'Fail2', 'Throw3', 'Good2' }, false
        );
        processor.recoverOnRetry = true;
        processor.setChunkSize(2).setMaxRetries(3);

        ContinuationProcessor next = finishDetachedChunk(processor);
        next = finishDetachedChunk(next);
        next = finishDetachedChunk(next);
        Assert.areEqual(3, next.records.size(), 'All failures from the first attempt reach retry');
        ContinuationProcessor retry = next;
        next = finishDetachedChunk(next);
        Assert.areEqual(retry, next, 'A retry can itself require continuation chunks');
        Assert.areEqual(2, next.getAttemptCount());
        Assert.isNull(finishDetachedChunk(next), 'Successful retry chunks must discard old failures');
        Assert.areEqual(1, retryBatchesCreated);
        Assert.isNull(exhaustedChunkFailures);
        Assert.areEqual(2, chunkAttempts.get('Fail1'));
        Assert.areEqual(2, chunkAttempts.get('Fail2'));
        Assert.areEqual(2, chunkAttempts.get('Throw3'));
        Assert.areEqual(1, chunkAttempts.get('Good1'));
        Assert.areEqual(1, chunkAttempts.get('Good2'));
    }

    @isTest
    static void testFailedRecordsContinueWithRemainingChunkWork() {
        ContinuationProcessor processor = new ContinuationProcessor(new List<Object>{
            new Account(Id = '001000000000001', Name = 'FailEarly'),
            new Account(Id = '001000000000002', Name = 'GoodRemaining')
        }, true);
        processor.setChunkSize(1).setMaxRetries(0);

        ContinuationProcessor next = finishDetachedChunk(processor);
        Assert.areEqual(processor, next, 'An early failure must not starve the remaining SObject');
        Assert.areEqual(0, retryBatchesCreated, 'Continuation does not bypass the disabled retry budget');
        Assert.isNull(finishDetachedChunk(next));
        Assert.areEqual(1, chunkAttempts.get('FailEarly'), 'A disabled retry must not run the failure again');
        Assert.areEqual(1, chunkAttempts.get('GoodRemaining'), 'Remaining work still completes');
        Assert.areEqual(1, exhaustedChunkFailures.size(), 'The retained failure reaches exhaustion reporting');
        Assert.areEqual(0, retryBatchesCreated);
    }

    /**
     * The retry batch must inherit the delay and fail-fast settings the caller configured.
     *
     * createNew() carries only the attempt, the retry ceiling and the chunk size - every real
     * implementation in this codebase does exactly that - so anything else resets to its field
     * default on the way through. Because the *next* retry is scheduled from the new instance's own
     * config, a dropped delay means a configured wait survives exactly one retry and every attempt
     * after that fires back to back.
     *
     * That was observed live: a Liquid Inventory contacts payload configured for 5 attempts one
     * minute apart burned all five in about ninety seconds and was abandoned four seconds before the
     * lead conversion it was waiting on completed. The finalizer now copies both settings onto the
     * retry batch.
     */
    @isTest
    static void testRetryBatchInheritsDelayAndFailFast() {
        staticLastRetryBatch = null;
        MockQueueableProcessor processor = new MockQueueableProcessor(new List<Object>{ 'record1' });
        processor.shouldFailProcessing = true;
        processor.setMaxRetries(3).setDelayMinutes(3).setFailFast(true);

        Test.startTest();
        System.enqueueJob(processor);
        Test.stopTest();

        Assert.isNotNull(staticLastRetryBatch, 'A failed record should have produced a retry batch');
        Assert.areEqual(3, staticLastRetryBatch.getDelayMinutes(),
            'The retry batch schedules the next attempt from its own config, so it must carry the configured delay');
        Assert.areEqual(true, staticLastRetryBatch.getFailFast(),
            'and the fail-fast setting, which createNew() drops for the same reason');
        Assert.areEqual(3, staticLastRetryBatch.getMaxRetries(), 'The retry ceiling is carried by createNew() itself');
    }
}
