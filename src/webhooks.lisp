;;;; Webhook signatures (the Standard Webhooks scheme): HMAC-SHA256 over "<id>.<timestamp>.<raw body>".

(in-package #:email-validation)

(defun refuse (message)
  (error 'webhook-verification-error :message message))

(defun payload-octets (payload)
  (typecase payload
    (string (utf-8-octets payload))
    (vector (as-octets payload))
    (t (check nil "The payload must be the body as a string or a vector of bytes."))))

(defun signature-of (secret id timestamp payload)
  (when (or (null secret) (equal secret "")) (refuse "Missing webhook secret."))
  (let ((key (base64-decode (if (uiop:string-prefix-p "whsec_" secret) (subseq secret 6) secret))))
    (when (or (null key) (zerop (length key)))
      (refuse "The webhook secret is not valid (expected whsec_ followed by base64)."))
    (hmac-sha-256 key (join-octets (utf-8-octets (format nil "~a.~a." id timestamp)) payload))))

(defun header-values (headers name)
  "The values of a header joined with a space; nil when it is missing or not a string. HEADERS is an alist, a hash table
or a plist of names (strings in any case, or symbols) to strings or lists of strings."
  (let ((values '()))
    (flet ((note (key value)
             (when (string-equal (string key) name)
               (dolist (one (if (listp value) value (list value))) (push one values)))))
      (cond ((hash-table-p headers) (maphash #'note headers))
            ((consp (first headers)) (loop for (key . value) in headers do (note key value)))
            (t (loop for (key value) on headers by #'cddr do (note key value)))))
    (when (and values (every #'stringp values))
      (format nil "~{~a~^ ~}" (reverse values)))))

(defun verify-webhook (payload headers secret &key (tolerance +default-webhook-tolerance+) now)
  "Checks that a delivery is genuine and recent; its event, an OBJECT with type, timestamp and data.

PAYLOAD: the request's body exactly as it came, a string or bytes, before any JSON library read it. HEADERS: an alist, a
plist or a hash table of names, in any case, to strings or lists of strings. SECRET: the endpoint's (whsec_...).
TOLERANCE: seconds the timestamp may be from now. Signals a WEBHOOK-VERIFICATION-ERROR for a delivery not to be trusted.
A delivery that is sent again keeps its webhook-id: use it to handle each event once."
  (let ((body (payload-octets payload))
        (id (header-values headers "webhook-id"))
        (timestamp (header-values headers "webhook-timestamp"))
        (signatures (header-values headers "webhook-signature")))
    (when (some (lambda (value) (or (null value) (string= value ""))) (list id timestamp signatures))
      (refuse "Missing webhook headers."))
    (unless (and (digits-p timestamp) (<= (length timestamp) 12))
      (refuse "Invalid webhook timestamp."))
    ;; unless <=: a tolerance that is not a number refuses the delivery
    (unless (<= (abs (- (or now (funcall *now*)) (parse-integer timestamp))) tolerance)
      (refuse "Webhook timestamp is outside the allowed tolerance."))
    (let ((expected (signature-of secret id timestamp body)))
      (unless (loop for entry in (uiop:split-string signatures :separator '(#\Space #\Tab #\Newline #\Return))
                    ;; a server that joins repeated headers with ", " leaves a comma behind
                    for signature = (if (uiop:string-suffix-p entry ",") (subseq entry 0 (1- (length entry))) entry)
                    for given = (and (uiop:string-prefix-p "v1," signature) (base64-decode (subseq signature 3)))
                    thereis (and given (same-octets-p given expected)))
        (refuse "No webhook signature matched.")))
    (or (read-json body) (refuse "The webhook body is not JSON."))))

(defun sign-webhook (message-id timestamp payload secret)
  "The webhook-signature value of a payload, for your own tests."
  (concatenate 'string "v1," (base64-encode (signature-of secret message-id timestamp (payload-octets payload)))))
