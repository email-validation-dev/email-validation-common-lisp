;;;; Bulk jobs: create, follow, start, cancel, and the results as bytes, from a file, or into one.

(in-package #:email-validation)

(defun check-job-id (job-id)
  (unless (and (stringp job-id) (= (length job-id) 26) (uiop:string-prefix-p "job_" job-id)
               (every (lambda (c) (and (< (char-code c) 128) (alphanumericp c))) (subseq job-id 4)))
    (error (failure-of 'invalid-request-error 0 "invalid_request"
                       "Not a bulk job id (expected job_ followed by 22 letters and digits)."))))

(defun file-body (file)
  "What to send for a file: a pathname as it is (curl reads it), a string or a vector of bytes as its content, a stream
of bytes read to its end."
  (typecase file
    (pathname (check (uiop:file-exists-p file) "There is no file ~a." file) (truename file))
    (string (utf-8-octets file))
    (vector (as-octets file))
    (stream (let ((out (make-buffer 65536)) (piece (make-octets 65536)))
              (loop for end = (read-sequence piece file)
                    until (zerop end)
                    do (loop for i below end do (vector-push-extend (aref piece i) out (length out))))
              (as-octets out)))
    (t (check nil "FILE must be a pathname, a string, a vector of bytes or a stream of them."))))

(defun list-key (given)
  "The caller's Idempotency-Key, checked (a line break would add a header), or a new random one for one call."
  (cond (given (check (and (stringp given) (<= 1 (length given) 255)
                           (every (lambda (c) (<= 33 (char-code c) 126)) given))
                      "The idempotency key must be 1 to 255 visible ASCII characters without spaces.")
               given)
        (t (let ((bytes (make-octets 16)))
             (with-open-file (in #p"/dev/urandom" :element-type '(unsigned-byte 8))
               (read-sequence bytes in))
             (format nil "~(~{~2,'0x~}~)" (coerce bytes 'list))))))

(defun bulk-create (client &key (emails nil emails-p) (file nil file-p) (content-type "text/csv") column
                             (has-header nil has-header-p) (start nil start-p) webhook-endpoint-id
                             idempotency-key request-timeout)
  "Creates a job, which is analyzed first; the job.

Exactly one of EMAILS, a list of addresses (up to 100,000), and FILE: a pathname, or the content of a file as a string, a
vector of bytes or a stream of bytes (up to 100 MB). CONTENT-TYPE of a file: \"text/csv\", or \"text/plain\" with one
address per line. COLUMN: the header or the number, from 1, of the column with the addresses. START nil: the job waits in
ready until you start it. IDEMPOTENCY-KEY: your own key for this list (1 to 255 visible ASCII characters, no personal
data), the same each time you send the same list, such as the SHA-256 of the file; within 24 hours the API answers with
the first job and charges nothing again. Without it each call sends a new random key, the same on every attempt, which
protects only that call's own retries. A call that still ends in a CONNECTION-ERROR may have created the job: call it
again with your own key, or look under Bulk lists in the dashboard first."
  (check (not (eq emails-p file-p)) "Pass exactly one of :EMAILS and :FILE.")
  (check (member content-type '("text/csv" "text/plain") :test #'equal)
         "The content type must be text/csv or text/plain.")
  (when emails-p
    (check (and (typep emails 'sequence) (not (stringp emails)) (every #'stringp emails))
           "The emails must be a list of strings."))
  (call-json client "POST"
             (format nil "/v1/bulk~a" (query-string `(("column" ,column)
                                                      ("has_header" ,(flag has-header has-header-p))
                                                      ("start" ,(flag start start-p))
                                                      ("webhook_endpoint_id" ,webhook-endpoint-id))))
             :body (if emails-p
                       (utf-8-octets (to-json (make-object (list (cons "emails" (coerce emails 'vector))))))
                       (file-body file))
             :content-type (if emails-p "application/json" content-type)
             :transfer-p file-p
             :idempotency-key (list-key idempotency-key)
             :request-timeout request-timeout))

(defun job-call (client method job-id suffix request-timeout)
  (check-job-id job-id)
  (call-json client method (format nil "/v1/bulk/~a~a" job-id suffix) :request-timeout request-timeout))

(defun bulk-get (client job-id &key request-timeout)
  "The job as it is now."
  (job-call client "GET" job-id "" request-timeout))

(defun bulk-start (client job-id &key request-timeout)
  "Starts a job that is ready; its credits are held now."
  (job-call client "POST" job-id "/start" request-timeout))

(defun bulk-cancel (client job-id &key request-timeout)
  "Cancels a job; the credits it held and did not use are free again."
  (job-call client "DELETE" job-id "" request-timeout))

(defun job-ended-p (job)
  "Whether a job is completed, failed, cancelled or expired."
  (wordp (field job "status") *terminal-bulk-job-statuses*))

(defun bulk-wait (client job-id &key (interval 5) timeout on-progress request-timeout)
  "Looks at a job until it has ended, or is ready with an error_code: it could not start and will not go on by itself; the
job. A job created with :START NIL stays ready: start it first.

INTERVAL: seconds between two looks, 1 at least. TIMEOUT: seconds, after which a CONNECTION-ERROR is signalled; none
unless you set it. ON-PROGRESS: called with the job at every look."
  (check-job-id job-id)
  (check (or (null timeout) (positive-seconds-p timeout)) "The timeout must be a positive number of seconds.")
  (let ((interval (max 1 (or interval 5)))
        (end (and timeout (+ (funcall *now*) timeout))))
    (loop
      (let ((job (bulk-get client job-id :request-timeout request-timeout)))
        (when on-progress (funcall on-progress job))
        (when (or (job-ended-p job)
                  (and (equal (field job "status") "ready")
                       (stringp (field job "error_code"))
                       (string/= (field job "error_code") "")))
          (return job))
        (when (and end (> (+ (funcall *now*) interval) end))
          (error (failure-of 'connection-error 0 "timeout"
                             ;; only a status of ours: the answer could quote the key
                             (format nil "Bulk job ~a is still ~a." job-id
                                     (if (wordp (field job "status") *bulk-job-statuses*)
                                         (field job "status")
                                         "in an unknown state")))))
        (funcall *sleep* interval)))))

(defun filter-words (filter)
  "The value of the filter parameter; nil for none."
  (let ((words (if (listp filter) filter (list filter))))
    (check (or (equal filter "all") (every #'statusp words))
           "The filter must be \"all\", or one or more of the statuses ~{~a~^, ~}." *statuses*)
    (format nil "~{~a~^,~}" words)))

(defun range-size (range)
  "The number of bytes in \"bytes=<first>-<last>\"; nil for a range without a last byte."
  (let ((dash (position #\- range)))
    (when (and dash (uiop:string-prefix-p "bytes=" range)
               (digits-p (subseq range 6 dash)) (digits-p (subseq range (1+ dash))))
      (max 1 (- (parse-integer range :start (1+ dash)) (parse-integer range :start 6 :end dash) -1)))))

(defun check-csv (response)
  "Refuses an answer that is not CSV: a proxy's web page must never be taken for the results file."
  (let* ((value (or (header response "Content-Type") ""))
         (type (string-downcase (string-trim '(#\Space #\Tab) (subseq value 0 (position #\; value))))))
    (unless (string= type "text/csv")
      (error (unexpected response
                         (format nil "The API answered with something other than CSV (HTTP ~d, ~a)."
                                 (response-status response)
                                 ;; any other header text is a stranger's and is not quoted
                                 (cond ((member type '("text/html" "text/plain" "application/json") :test #'string=) type)
                                       ((string= type "") "no content type")
                                       (t "another type"))))))))

(defun results-call (client job-id output &key (filter nil filter-p) columns (escape-formulas nil escape-p) range
                                            request-timeout)
  "Has the results written to the file OUTPUT, or gives them as the answer's body where the transport does."
  (check-job-id job-id)
  (check (or (not filter-p) filter) "The filter must not be empty.")
  (check (or (null range) (and (stringp range) (every (lambda (c) (<= 32 (char-code c) 126)) range)))
         "The range must be a plain text such as bytes=0-1048575.")
  (let ((response (call client "GET"
                        (format nil "/v1/bulk/~a/results~a" job-id
                                (query-string `(("filter" ,(when filter-p (filter-words filter)))
                                                ("columns" ,columns)
                                                ("escape_formulas" ,(flag escape-formulas escape-p)))))
                        :accept "text/csv" :range range :transfer-p t :output output
                        :most (and range (range-size range))
                        :request-timeout request-timeout)))
    (check-csv response)
    (when (and range (/= (response-status response) 206))
      (error (failure-of 'invalid-request-error (response-status response) "invalid_request"
                         (concatenate 'string "This download cannot be fetched in parts: use filter \"all\" (or valid, "
                                      "invalid or unknown alone with escape-formulas nil) and columns \"original\" "
                                      "with a range.")
                         :request-id (header response "X-Request-Id"))))
    ;; a transport of your own can give the bytes back instead of writing them
    (let ((body (response-body response)))
      (when body
        (write-octets (if (stringp body) (utf-8-octets body) body) output)))
    output))

(defun call-with-bulk-results (function client job-id &rest options &key filter columns escape-formulas range
                                                                      request-timeout)
  "Calls FUNCTION with a stream of the bytes of the results, a CSV file (UTF-8), and returns what it returns.

FILTER: \"all\", one status, or a list of statuses. COLUMNS: \"original\" or \"email_only\". ESCAPE-FORMULAS nil: cells
that a spreadsheet would run as a formula stay as they are. RANGE: a part of the file, such as \"bytes=0-1048575\"."
  (declare (ignore filter columns escape-formulas range request-timeout))
  (call-with-private-directory
   (lambda (directory)
     (let ((file (in-directory "results" directory)))
       (apply #'results-call client job-id file options)
       (if (probe-file file)
           (with-open-file (in file :element-type '(unsigned-byte 8)) (funcall function in))
           (funcall function (make-concatenated-stream)))))))

(defun bulk-results (client job-id &rest options &key filter columns escape-formulas range request-timeout)
  "The results as a string, all in memory, with the options of CALL-WITH-BULK-RESULTS. For a large list use that function
or BULK-DOWNLOAD."
  (declare (ignore filter columns escape-formulas range request-timeout))
  (let ((bytes (apply #'call-with-bulk-results
                      (lambda (in)
                        (let ((bytes (make-octets (if (typep in 'file-stream) (file-length in) 0))))
                          (read-sequence bytes in)
                          bytes))
                      client job-id options)))
    (or (utf-8-string bytes) (latin-1-string bytes))))

(defparameter *settle-script*
  "p=$1
if [ -L \"$p\" ]; then p=$(readlink -f -- \"$p\") && [ -e \"$p\" ] || exit 3; fi
if [ -e \"$p\" ] && [ ! -f \"$p\" ]; then exit 3; fi
printf '%s.' \"$p\""
  "Prints the file a path stands for (a link followed to its end), then a dot; exit 3 for what is not a regular file.")

(defparameter *move-script*
  "m=600
if [ -f \"$2\" ]; then m=$(stat -c %a -- \"$2\" 2>/dev/null || stat -f %Lp -- \"$2\") || exit 4; fi
chmod \"$m\" \"$1\" && mv -f -- \"$1\" \"$2\" && wc -c < \"$2\""
  "Moves the first file onto the second one, with the permissions of a file already there, and prints its size.")

(define-condition simple-file-error (file-error simple-condition) ()
  (:report (lambda (condition stream)
             (apply #'format stream (simple-condition-format-control condition)
                    (simple-condition-format-arguments condition)))))

(defun run-script (script what &rest arguments)
  (multiple-value-bind (output error-output exit)
      (uiop:run-program (list* "sh" "-c" script "sh" arguments) :output :string :error-output nil
                                                                :ignore-error-status t)
    (declare (ignore error-output))
    (unless (eql exit 0)
      (error 'simple-file-error :pathname (first (last arguments)) :format-control "~a: ~a"
                                :format-arguments (list what (first (last arguments)))))
    output))

(defun bulk-download (client job-id path &rest options &key filter columns escape-formulas request-timeout)
  "Writes the results into the file PATH without holding them in memory, and returns its size in bytes.

The bytes go into a new directory beside it that only you can enter, and the file is moved onto PATH when it is complete:
a file already there is replaced only then, and a call that fails leaves it as it was. A link at PATH is followed. An
interrupted download starts over. The options are those of CALL-WITH-BULK-RESULTS, without RANGE."
  (declare (ignore filter columns escape-formulas request-timeout))
  (check-job-id job-id)
  (let* ((given (if (pathnamep path) (native path) path))
         (settled (run-script *settle-script* "The download path is not a regular file" given))
         (target (subseq settled 0 (1- (length settled)))))
    (call-with-private-directory
     (lambda (directory)
       (let ((file (in-directory "results" directory)))
         (apply #'results-call client job-id file options)
         (unless (probe-file file) (write-octets #() file))  ; curl makes no file for an empty answer
         (parse-integer (run-script *move-script* "The download could not be moved into place" (native file) target)
                        :junk-allowed t)))
     ;; beside the file, so that the move is one step
     (subseq target 0 (1+ (or (position #\/ target :from-end t) -1))))))
