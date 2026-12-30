;;;; What a call signals: one family for every failed call, and three conditions outside it.

(in-package #:email-validation)

(define-condition email-validation-error (error)
  ((status :initarg :status :initform 0 :reader error-status
           :documentation "The HTTP status; 0 when no answer arrived, or the call was refused before it was sent.")
   (code :initarg :code :reader error-code
         :documentation "An API error code, or connection_error, timeout or unexpected_response.")
   (message :initarg :message :reader error-message
            :documentation "For people; it may change. Branch on the class or the code.")
   (request-id :initarg :request-id :initform nil :reader error-request-id)
   (retry-after :initarg :retry-after :initform nil :reader error-retry-after
                :documentation "Whole seconds, when the answer said how long to wait; else nil."))
  (:documentation "A call that failed; signalled itself for an answer that is not what the API sends.")
  (:report (lambda (condition stream)
             ;; never the key or an address
             (format stream "~a (status ~d, code ~a~@[, request id ~a~]): ~a"
                     (string-downcase (type-of condition)) (error-status condition) (error-code condition)
                     (error-request-id condition) (error-message condition)))))

(macrolet ((define (name documentation)
             `(define-condition ,name (email-validation-error) () (:documentation ,documentation))))
  (define invalid-request-error "400, 411, 413 and other 4xx; status 0 for a malformed job id.")
  (define authentication-error "401: a missing, wrong or revoked key.")
  (define insufficient-credits-error "402: not enough credits; nothing was charged.")
  (define permission-denied-error "403: the key lacks the permission.")
  (define not-found-error "404")
  (define conflict-error "409: the job is not in a state that allows this.")
  (define rate-limit-error "429: see ERROR-RETRY-AFTER.")
  (define service-unavailable-error "503: temporarily unavailable; nothing was charged.")
  (define server-error "500, other 5xx, and a redirect (never followed).")
  (define connection-error "No answer: code connection_error or timeout."))

(defun error-kind (condition)
  "The class of a failed call as a keyword, such as :RATE-LIMIT-ERROR."
  (intern (symbol-name (type-of condition)) :keyword))

(define-condition argument-error (error)
  ((message :initarg :message :reader error-message))
  (:documentation "A wrong argument, refused before anything was sent.")
  (:report (lambda (condition stream) (write-string (error-message condition) stream))))

(define-condition webhook-verification-error (error)
  ((message :initarg :message :reader error-message))
  (:documentation "A webhook delivery that is not genuine, too old or unreadable: answer it with a 400.")
  (:report (lambda (condition stream) (write-string (error-message condition) stream))))

(defun check (true message &rest arguments)
  (unless true
    (error 'argument-error :message (apply #'format nil message arguments))))

(defun class-of-status (status)
  (case status
    (401 'authentication-error)
    (402 'insufficient-credits-error)
    (403 'permission-denied-error)
    (404 'not-found-error)
    (409 'conflict-error)
    (429 'rate-limit-error)
    (503 'service-unavailable-error)
    (t (if (<= 400 status 499) 'invalid-request-error 'server-error))))
