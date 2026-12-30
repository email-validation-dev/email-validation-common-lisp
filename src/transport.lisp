;;;; The seam between the SDK and HTTP, and the built-in transport: the curl command-line tool, one process per request.
;;;;
;;;; A transport is a function from a REQUEST to a response (MAKE-RESPONSE). It signals TRANSPORT-FAILURE when no answer
;;;; arrived, never follows a redirect, never sends a request again by itself, and sends every request on a connection
;;;; that no other request used.

(in-package #:email-validation)

(defstruct (request (:copier nil))
  "One attempt to send. Its headers hold the key and its body the address, so it prints as its method and URL only."
  (method "GET" :read-only t)
  (url "" :read-only t)
  (headers nil :read-only t)      ; a list of (name . value)
  (body nil :read-only t)         ; octets, the pathname of a file to send, or nil for no body
  (timeout 30 :read-only t)       ; seconds: of the whole attempt; for a transfer the longest time without a byte moving
  (transfer-p nil :read-only t)   ; a file upload or a results download
  (drain 0 :read-only t)          ; seconds more while a body leaves, for what is in the send buffer
  (output nil :read-only t)       ; the pathname the answer's body goes to, for a results download; else nil
  (most nil :read-only t))        ; the most bytes a good answer can have, when that is known

(defmethod print-object ((request request) stream)
  (print-unreadable-object (request stream)
    (format stream "~a ~a, headers and body hidden" (request-method request) (request-url request))))

(defstruct (response (:constructor make-response (status &key headers body)) (:copier nil))
  (status 200 :read-only t)
  (headers nil :read-only t)      ; a list of (name . value), names in any case
  (body nil :read-only t))        ; octets or a string; nil when a good answer went to the request's output

(define-condition transport-failure (error)
  ((timeout-p :initarg :timeout-p :initform nil :reader transport-failure-timeout-p))
  (:documentation "No answer arrived, or it stopped before its end; :TIMEOUT-P says that it took too long.")
  (:report "No answer."))

(defun header (response name)
  "The values of a header, joined with a space; nil when it was not sent."
  (let ((values (loop for (key . value) in (response-headers response)
                      when (string-equal key name) collect value)))
    (when values (format nil "~{~a~^ ~}" values))))

(defvar *curl-program* "curl"
  "The curl command the built-in transport runs: a name found on the PATH, or the path of one.")

(defun native (pathname)
  (uiop:native-namestring pathname))

(defun file-octets (pathname)
  (with-open-file (in pathname :element-type '(unsigned-byte 8))
    (let ((bytes (make-octets (file-length in))))
      (read-sequence bytes in)
      bytes)))

(defun write-octets (bytes pathname)
  (with-open-file (out pathname :direction :output :element-type '(unsigned-byte 8) :if-exists :supersede)
    (write-sequence bytes out)))

(defun call-with-private-directory (function &optional near)
  "Calls FUNCTION with a new directory only this user can enter, which is deleted afterwards. NEAR is the directory to
make it in, with its last slash."
  (let* ((name (string-right-trim '(#\Newline)
                                  (uiop:run-program
                                   (list "mktemp" "-d" (format nil "~a.email-validation.XXXXXXXX"
                                                               (or near (native (uiop:temporary-directory)))))
                                   :output :string)))
         (directory (uiop:ensure-directory-pathname (uiop:parse-native-namestring name))))
    (unwind-protect (funcall function directory)
      (uiop:run-program (list "rm" "-rf" "--" name) :ignore-error-status t))))

(defun in-directory (name directory)
  (merge-pathnames (make-pathname :name name :type nil :version nil) directory))

(defun curl-configuration (request directory)
  "What curl reads from a file in DIRECTORY: the key and the URL are never on its command line, which others can see."
  (with-output-to-string (out)
    (flet ((option (name value)
             (format out "~a = ~a~%" name
                     (if (stringp value)
                         ;; curl reads line by line: a line break in the name of a file must not begin an option
                         (with-output-to-string (quoted)
                           (write-char #\" quoted)
                           (loop for c across value
                                 do (case c
                                      (#\Newline (write-string "\\n" quoted))
                                      (#\Return (write-string "\\r" quoted))
                                      (t (when (find c "\"\\") (write-char #\\ quoted))
                                         (write-char c quoted))))
                           (write-char #\" quoted))
                         value))))
      (option "url" (request-url request))
      (option "request" (request-method request))
      (option "proto" "=http,https")
      (option "dump-header" (native (in-directory "head" directory)))
      (option "output" (native (or (request-output request) (in-directory "answer" directory))))
      (option "write-out" "%{http_code}")
      (loop for (name . value) in (request-headers request)
            do (option "header" (format nil "~a: ~a" name value)))
      (option "header" "Expect:")
      (let ((body (request-body request))
            (seconds (+ (request-timeout request) (request-drain request))))
        (cond ((null body)
               (unless (string= (request-method request) "GET")
                 (option "header" "Content-Length: 0")))
              ((pathnamep body) (option "data-binary" (format nil "@~a" (native body))))
              (t (let ((file (in-directory "body" directory)))
                   (write-octets body file)
                   (option "data-binary" (format nil "@~a" (native file))))))
        ;; at least a thousandth of a second: curl takes 0.000 as no limit
        (format out "connect-timeout = ~,3f~%" (max 1/1000 (request-timeout request)))
        ;; One second more for a transfer: curl measures the speed about once a second and judges by its last measurement.
        ;; "Nothing yet" can so still count when bytes have begun to flow, and a transfer that moves was cut up to a
        ;; second early.
        (if (request-transfer-p request)
            (format out "speed-limit = 1~%speed-time = ~d~%" (1+ (ceiling seconds)))
            (format out "max-time = ~,3f~%" (max 1/1000 seconds))))
      (when (request-most request)
        (format out "max-filesize = ~d~%" (request-most request))))))

(defun parse-head (text)
  "The headers of the last answer in what curl noted (an interim answer comes before it)."
  (let ((headers '()))
    (with-input-from-string (in text)
      (loop for line = (read-line in nil)
            while line
            do (let* ((line (string-right-trim '(#\Return) line)) (colon (position #\: line)))
                 (cond ((uiop:string-prefix-p "HTTP/" line) (setf headers '()))
                       (colon (push (cons (subseq line 0 colon)
                                          (string-trim '(#\Space #\Tab) (subseq line (1+ colon))))
                                    headers))))))
    (nreverse headers)))

(defun latin-1-string (bytes)
  (map 'string #'code-char bytes))

(defun curl-transport (request)
  "The built-in transport."
  (call-with-private-directory
   (lambda (directory)
     ;; a file of ours: UIOP would write a stream for curl into a temporary file that others can read
     (write-octets (utf-8-octets (curl-configuration request directory)) (in-directory "config" directory))
     (multiple-value-bind (output error-output exit)
         ;; -q first: no .curlrc is read, so nothing turns redirects or retries on
         (uiop:run-program (list *curl-program* "-q" "--silent"
                                 "--config" (native (in-directory "config" directory)))
                           :output :string :error-output nil :ignore-error-status t)
       (declare (ignore error-output))
       (let ((status (or (parse-integer output :junk-allowed t) 0))
             (head (in-directory "head" directory))
             (answer (in-directory "answer" directory)))
         ;; 63: the answer is larger than a good one can be, and curl left it unread; a part (206) is then cut or missing
         (unless (and (or (eql exit 0) (and (eql exit 63) (/= status 206))) (>= status 200) (probe-file head))
           (error 'transport-failure :timeout-p (eql exit 28)))
         (make-response status
                        :headers (parse-head (latin-1-string (file-octets head)))
                        ;; a download's bytes stay in their file; the body of an error is always read
                        :body (let ((file (or (request-output request) answer)))
                                (cond ((and (request-output request) (<= status 299)) nil)
                                      ((and (eql exit 0) (probe-file file)) (file-octets file))
                                      (t (make-octets 0))))))))))
