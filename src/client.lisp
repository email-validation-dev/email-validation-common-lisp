;;;; The client: its options, the one place where a request is sent and repeated, and the calls without a job.

(in-package #:email-validation)

(defclass client ()
  ((key :initarg :key :reader client-key)
   (base-url :initarg :base-url :reader client-base-url)
   (timeout :initarg :timeout :reader client-timeout)
   (max-retries :initarg :max-retries :reader client-max-retries)
   (max-retry-wait :initarg :max-retry-wait :reader client-max-retry-wait)
   (transport :initarg :transport :reader client-transport))
  (:documentation "Made by MAKE-CLIENT. Nothing in it changes, so any thread may use it."))

(defmethod print-object ((client client) stream)
  (print-unreadable-object (client stream :type t)
    (format stream "~a, key redacted" (client-base-url client))))

(defvar *sleep* 'sleep "For tests: called with the seconds to wait.")

(defvar *now* (lambda () (- (get-universal-time) 2208988800)) "For tests: gives the seconds since 1970.")

(defun space-or-control-p (char)
  (or (<= (char-code char) 32) (= (char-code char) 127)))

(defun names-host-p (host)
  "Whether HOST, percent-decoded, has a character that is neither a dot nor a colon, and no space or control character."
  (let ((i 0) (named nil))
    (loop while (< i (length host))
          do (let ((c (char host i)))
               (incf i)
               (when (char= c #\%)
                 (let ((code (and (<= (+ i 2) (length host))
                                  (digit-char-p (char host i) 16)
                                  (digit-char-p (char host (1+ i)) 16)
                                  (parse-integer host :start i :end (+ i 2) :radix 16))))
                   (unless code (return-from names-host-p nil))
                   (setf c (code-char code))
                   (incf i 2)))
               (when (space-or-control-p c) (return-from names-host-p nil))
               (unless (find c ".:") (setf named t))))
    named))

(defun valid-base-url-p (url)
  (and (stringp url)
       (notany #'space-or-control-p url)
       (if (uiop:string-prefix-p "https://" url)
           (let* ((rest (subseq url 8))
                  (authority (subseq rest 0 (position-if (lambda (c) (find c "/\\?#")) rest)))
                  (host (subseq authority (1+ (or (position #\@ authority :from-end t) -1)))))
             (if (uiop:string-prefix-p "[" host)
                 (let ((end (position #\] host)))
                   (and end (names-host-p (subseq host 1 end))))
                 (names-host-p (subseq host 0 (position #\: host)))))
           ;; plain http only to this machine: exactly one of three hosts, then a port, a path or nothing
           (loop for start in '("http://localhost" "http://127.0.0.1" "http://[::1]")
                 thereis (and (uiop:string-prefix-p start url)
                              (let ((rest (subseq url (length start))))
                                (when (uiop:string-prefix-p ":" rest)
                                  (setf rest (string-left-trim "0123456789" (subseq rest 1))))
                                (or (string= rest "") (char= (char rest 0) #\/))))))))

(defun positive-seconds-p (value)
  (and (realp value) (< 0 value 1000000000)))

(defun make-client (api-key &key (base-url +default-base-url+) (timeout 30) (max-retries 2) (max-retry-wait 10)
                              (transport 'curl-transport))
  "A client of the API; make one and share it.

BASE-URL: +EU-BASE-URL+ keeps the data in the EU. TIMEOUT: seconds, the bound on each attempt; for file uploads and
results the longest time without a byte moving. MAX-RETRIES: attempts after the first one, for answers that are never
charged, and for a GET or a list without an answer. MAX-RETRY-WAIT: the longest single wait before a retry; an answer
that asks for more is signalled to you."
  (check (and (stringp api-key) (plusp (length api-key))
              (every (lambda (c) (< 32 (char-code c) 127)) api-key))
         "An API key is required (no whitespace).")
  (check (valid-base-url-p base-url)
         "The base URL must be an https URL that names a host (plain http only to localhost).")
  (check (positive-seconds-p timeout) "The timeout must be a positive number of seconds.")
  (make-instance 'client :key api-key
                         :base-url (string-right-trim "/" base-url)
                         :timeout timeout
                         :max-retries (max 0 max-retries)
                         :max-retry-wait (max 0 max-retry-wait)
                         :transport transport))

;;; Retry-After

(defun digits-p (text)
  (and (plusp (length text)) (every (lambda (c) (find c "0123456789")) text)))

(defun match-date (pattern text)
  "The fields of TEXT by PATTERN, whose letters Y, N (the month's name), D, h, m and s stand for a field and whose other
characters stand for themselves; a plist, or nil."
  (when (= (length pattern) (length text))
    (let ((found '()))
      (loop for p across pattern
            for c across text
            do (if (find p "YNDhms")
                   (push c (getf found (intern (string p) '#:email-validation)))
                   (unless (char= p c) (return-from match-date nil))))
      (loop for (key value) on found by #'cddr
            append (list key (coerce (reverse value) 'string))))))

(defun days-from-civil (year month day)
  "The days from 1970-01-01 to a date."
  (let* ((y (if (<= month 2) (1- year) year))
         (shifted (mod (+ month 9) 12)))
    (+ (* 365 y) (floor y 4) (- (floor y 100)) (floor y 400)
       (floor (+ (* 153 shifted) 2) 5) day -719469)))

(defun date-seconds (fields)
  "The seconds since 1970 of the fields MATCH-DATE found; nil when they name no moment."
  (flet ((number-of (key)
           (let ((text (string-left-trim " " (or (getf fields key) ""))))
             (and (digits-p text) (parse-integer text)))))
    (let ((year (number-of '|Y|)) (day (number-of '|D|))
          (month (position (getf fields '|N|) '("Jan" "Feb" "Mar" "Apr" "May" "Jun" "Jul" "Aug" "Sep" "Oct" "Nov" "Dec")
                           :test #'equal))
          (hour (number-of '|h|)) (minute (number-of '|m|)) (second (number-of '|s|)))
      (when (and year day month hour minute second)
        (when (= (length (getf fields '|Y|)) 2)
          (incf year (if (< year 69) 2000 1900)))
        (let ((first (days-from-civil year (1+ month) 1))
              (next (if (= month 11) (days-from-civil (1+ year) 1 1) (days-from-civil year (+ month 2) 1))))
          (when (and (<= 1 day (- next first)) (< hour 24) (< minute 60) (< second 60))
            (+ (* 86400 (+ first day -1)) (* 3600 hour) (* 60 minute) second)))))))

(defun parse-http-date (text)
  "An HTTP date in any of its three forms (RFC 9110 section 5.6.7), as seconds since 1970."
  (loop for day in '("Monday" "Tuesday" "Wednesday" "Thursday" "Friday" "Saturday" "Sunday")
        for brief = (subseq day 0 3)
        do (flet ((after (start pattern)
                    (when (uiop:string-prefix-p start text)
                      (let ((fields (match-date pattern (subseq text (length start)))))
                        (when fields (return (date-seconds fields)))))))
             (after brief ", DD NNN YYYY hh:mm:ss GMT")
             (after day ", DD-NNN-YY hh:mm:ss GMT")
             (after brief " NNN DD hh:mm:ss YYYY"))))

(defun parse-retry-after (value now)
  "The whole seconds of a Retry-After header; nil for anything but digits and an HTTP date."
  (let ((text (string-trim '(#\Space #\Tab) (or value ""))))
    (if (digits-p text)
        (parse-integer text)
        (let ((at (parse-http-date text)))
          (and at (max 0 (ceiling (- at now))))))))

;;; one call

(defun percent-encode (text)
  (with-output-to-string (out)
    (loop for byte across (utf-8-octets text)
          for c = (code-char byte)
          do (if (and (< byte 128) (or (alphanumericp c) (find c "-._~")))
                 (write-char c out)
                 (format out "%~:@(~2,'0x~)" byte)))))

(defun query-string (parameters)
  "PARAMETERS is a list of (name value); one whose value is nil is not sent, and :TRUE and :FALSE are."
  (format nil "~@[?~{~a~^&~}~]"
          (loop for (name value) in parameters
                when value
                  collect (format nil "~a=~a" name
                                  (percent-encode (case value
                                                    (:true "true")
                                                    (:false "false")
                                                    (t (princ-to-string value))))))))

(defun flag (value supplied-p)
  "What QUERY-STRING takes for a yes or no that a caller may leave out."
  (cond ((not supplied-p) nil) (value :true) (t :false)))

(defun body-size (body)
  (cond ((null body) 0)
        ((pathnamep body) (with-open-file (in body :element-type '(unsigned-byte 8)) (file-length in)))
        (t (length body))))

(defun failure-of (class status code message &rest more)
  (apply #'make-condition class :status status :code code :message message more))

(defun quotes-request-p (client text)
  "Whether TEXT holds 12 characters of the client's key in a row, a shorter key as a whole, or an address (@, or the %40
a URL has for it): a proxy in front of the API can repeat the request, and an error's text ends in logs."
  (let* ((key (client-key client))
         (run (min 12 (length key))))
    (or (find #\@ text)
        (search "%40" text)
        (loop for start from 0 to (- (length key) run)
              thereis (search key text :start1 start :end1 (+ start run))))))

(defun without-key (client response)
  "The answer without the headers that quote the key or an address: a request id goes into errors."
  (make-response (response-status response)
                 :headers (remove-if (lambda (header) (quotes-request-p client (princ-to-string (cdr header))))
                                     (response-headers response))
                 :body (response-body response)))

(defun answer-error (client response)
  "The condition of an answer outside 2xx. A message or request id that quotes the key or an address is left out."
  (let* ((status (response-status response))
         (body (response-body response))
         (envelope (field (read-json (if (stringp body) (utf-8-octets body) (or body #()))) "error"))
         (code (field envelope "code"))
         (known (wordp code *error-codes*))
         (message (field envelope "message"))
         (request-id (field envelope "request_id")))
    (failure-of (class-of-status status) status
                (if known code "unexpected_response")
                (cond ((not known) (format nil "Unexpected HTTP ~d from the API." status))
                      ((and (stringp message) (not (quotes-request-p client message))) message)
                      (t code))
                :request-id (if (and known (stringp request-id) (not (quotes-request-p client request-id)))
                                request-id
                                (header response "X-Request-Id"))
                :retry-after (parse-retry-after (header response "Retry-After") (funcall *now*)))))

(defun unexpected (response message)
  (failure-of 'email-validation-error (response-status response) "unexpected_response" message
              :request-id (header response "X-Request-Id")))

(defun backoff (attempt)
  "min(8, 0.5 x 2^attempt) seconds, the upper half of it at random."
  (let ((base (min 8 (* 1/2 (expt 2 (min attempt 10))))))
    (+ (/ base 2) (* (/ base 2) (/ (random 1000001) 1000000)))))

(defun send-once (client request)
  "The answer to one attempt, or the condition that stands for none."
  (handler-case (let ((response (without-key client (funcall (client-transport client) request))))
                  (if (<= 200 (response-status response) 299) response (answer-error client response)))
    (transport-failure (failure)
      (if (transport-failure-timeout-p failure)
          (failure-of 'connection-error 0 "timeout" "The request timed out.")
          (failure-of 'connection-error 0 "connection_error" "The API could not be reached.")))
    ;; a transport's own error can quote the request, the key included, so it is not passed on
    (error () (failure-of 'connection-error 0 "connection_error" "The API could not be reached."))))

(defun retry-delay (client method key outcome attempt)
  "The seconds to wait before the next attempt; nil when there is none. KEY: the request's Idempotency-Key, or nil."
  (cond ((>= attempt (client-max-retries client)) nil)
        ;; without an answer it may have been charged or applied, so only a GET, or a list with its key, is sent again
        ((typep outcome 'connection-error) (and (or (string= method "GET") key) (backoff attempt)))
        ;; a 409 with Retry-After: the first upload with this key is still being stored
        ((and key (= (error-status outcome) 409) (error-retry-after outcome))
         (and (<= (error-retry-after outcome) (client-max-retry-wait client)) (error-retry-after outcome)))
        ;; these two are never charged when they are ours; one of a proxy or gateway does not say whether the API got
        ;; the request: like no answer
        ((and (member (error-status outcome) '(429 503)) (string/= (error-code outcome) "key_daily_cap")
              (or (string= method "GET") key
                  (and (string/= (error-code outcome) "unexpected_response")
                       (uiop:string-prefix-p "req_" (or (error-request-id outcome) "")))))
         (let ((wait (or (error-retry-after outcome) (backoff attempt))))
           (and (<= wait (client-max-retry-wait client)) wait)))))

(defun call (client method path &key body content-type (accept "application/json") range transfer-p output most
                                  request-timeout idempotency-key)
  "Sends a request by the retry rules; its 2xx answer, or an EMAIL-VALIDATION-ERROR."
  (check (or (null request-timeout) (positive-seconds-p request-timeout))
         "The request timeout must be a positive number of seconds.")
  (let ((request (make-request
                  :method method
                  :url (concatenate 'string (client-base-url client) path)
                  :headers `(("Authorization" . ,(concatenate 'string "Bearer " (client-key client)))
                             ("Accept" . ,accept)
                             ("User-Agent" . ,(format nil "email-validation-common-lisp/~a" +version+))
                             ,@(when body `(("Content-Type" . ,content-type)))
                             ,@(when range `(("Range" . ,range)))
                             ,@(when idempotency-key `(("Idempotency-Key" . ,idempotency-key))))
                  :body body
                  :timeout (or request-timeout (client-timeout client))
                  :transfer-p transfer-p
                  :drain (/ (min (body-size body) (* 4 1024 1024)) (* 128 1024))
                  :output output
                  :most most)))
    (loop for attempt from 0
          for outcome = (send-once client request)
          when (response-p outcome) return outcome
          do (let ((wait (retry-delay client method idempotency-key outcome attempt)))
               (unless wait (error outcome))
               (funcall *sleep* wait)))))

(defun call-json (client method path &rest options)
  "Sends a request; the OBJECT it answers with."
  (let* ((response (apply #'call client method path options))
         (body (response-body response)))
    (or (read-json (if (stringp body) (utf-8-octets body) (or body #())))
        (error (unexpected response "The API answered with something other than JSON.")))))

;;; the calls without a job

(defun validate (client email &key ip-address timeout (fresh nil fresh-p) request-timeout)
  "Checks one address, sent in the body of a POST and never in a URL; the result is an OBJECT to read with FIELD.

IP-ADDRESS: the one the person gave you the address from. TIMEOUT: seconds the API may spend, 5 to 15 (its own default is
10). FRESH: true checks again instead of reusing a recent result. REQUEST-TIMEOUT, which every call takes: seconds, in
place of the client's timeout for this call."
  (check (stringp email) "The email must be a string.")
  (call-json client "POST" "/v1/validate"
             :content-type "application/json"
             :request-timeout request-timeout
             :body (utf-8-octets
                    (to-json (make-object `(("email" . ,email)
                                            ,@(when ip-address `(("ip_address" . ,ip-address)))
                                            ,@(when timeout `(("timeout" . ,timeout)))
                                            ,@(when fresh-p `(("fresh" . ,(and fresh t))))))))))

(defun credits (client &key request-timeout)
  "The account's credits: balance, debt, pending and lots."
  (call-json client "GET" "/v1/credits" :request-timeout request-timeout))

(defun usage (client &key from to group-by request-timeout)
  "Credits used. FROM and TO are dates (\"2026-10-01\"), GROUP-BY is \"day\" or \"key\"."
  (call-json client "GET"
             (format nil "/v1/usage~a" (query-string `(("from" ,from) ("to" ,to) ("group_by" ,group-by))))
             :request-timeout request-timeout))

(defun status (client &key request-timeout)
  "Whether the service is working; costs nothing."
  (call-json client "GET" "/v1/status" :request-timeout request-timeout))
