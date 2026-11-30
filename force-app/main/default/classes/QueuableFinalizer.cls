public virtual class QueuableFinalizer implements System.Finalizer {
  public Boolean shouldRestart = false;

  protected final System.Queueable queueableApexInstance;

  public QueuableFinalizer(System.Queueable queueableApexInstance) {
    this.queueableApexInstance = queueableApexInstance;
  }

  public virtual void execute(System.FinalizerContext fc) {
    System.debug(LoggingLevel.DEBUG, 'Finalizer result: ' + fc?.getResult());
    System.debug(LoggingLevel.DEBUG, 'Should restart? ' + this.shouldRestart);

    switch on fc?.getResult() {
      when UNHANDLED_EXCEPTION {
        this.handleError(fc.getException());
      }
    }

    if (this.shouldRestart) {
      System.debug(LoggingLevel.DEBUG, 'Starting up again');
      System.enqueueJob(this.queueableApexInstance);
    }
  }

  protected virtual void handleError(Exception ex) {
    System.debug(LoggingLevel.ERROR, 'An error occurred during last queueable run: ' + ex.getTypeName() + ': ' + ex.getMessage() + ' | Stack trace: ' + ex.getStackTraceString());
  }
}
