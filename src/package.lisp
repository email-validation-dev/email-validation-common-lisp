(defpackage #:email-validation
  (:use #:common-lisp)
  (:documentation "Client of the email-validation.org API. Every name is meant to be written with a package prefix, such
as (:local-nicknames (:ev :email-validation)).")
  (:export
   ;; the client
   #:client #:make-client #:validate #:credits #:usage #:status
   ;; bulk jobs
   #:bulk-create #:bulk-get #:bulk-start #:bulk-cancel #:bulk-wait #:bulk-results #:call-with-bulk-results
   #:bulk-download #:job-ended-p
   ;; results
   #:field #:fields #:object #:to-json #:from-json
   ;; webhooks
   #:verify-webhook #:sign-webhook #:webhook-verification-error
   ;; conditions
   #:email-validation-error #:invalid-request-error #:authentication-error #:insufficient-credits-error
   #:permission-denied-error #:not-found-error #:conflict-error #:rate-limit-error #:service-unavailable-error
   #:server-error #:connection-error #:argument-error
   #:error-kind #:error-status #:error-code #:error-message #:error-request-id #:error-retry-after
   ;; the transport
   #:request #:request-method #:request-url #:request-headers #:request-body #:request-timeout #:request-transfer-p
   #:request-drain #:make-response #:transport-failure #:curl-transport #:*curl-program*
   ;; the words of the API
   #:+version+ #:+default-base-url+ #:+eu-base-url+ #:+sandbox-domain+ #:+default-webhook-tolerance+
   #:*statuses* #:*reasons-by-status* #:*reasons* #:*actions* #:*smtp-providers* #:*bulk-job-statuses*
   #:*terminal-bulk-job-statuses* #:*bulk-job-error-codes* #:*error-codes* #:*client-error-codes* #:*webhook-events*
   #:statusp #:reasonp #:reason-status #:reason-action #:sandbox-address))
