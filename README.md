# email-validation.org Common Lisp SDK

Official Common Lisp client for the [email-validation.org](https://email-validation.org) API: validate single addresses,
read credits, usage and service status, run bulk jobs (upload, wait, results, download) and verify webhook signatures.
Portable code that needs no other library: it brings its own JSON reader and its own SHA-256, and the built-in HTTP
transport runs the `curl` command-line tool. For Linux, macOS and other Unix systems. Tested on Armed Bear Common Lisp
1.9.2 (OpenJDK 27) with curl 8.14.1. On SBCL it has checked an address through the live API. Other Lisps
have not been run yet.

Documentation: https://email-validation.org/docs/sdks/common-lisp/

## Install

Put it where ASDF finds systems, such as `~/common-lisp/`:

```sh
git clone --depth 1 --branch v1.0.2 https://github.com/email-validation-dev/email-validation-common-lisp.git ~/common-lisp/email-validation-common-lisp
```

Then load it:

```text
(asdf:load-system "email-validation-sdk")
```

The built-in transport needs the `curl` command on the `PATH`, and the commands `mktemp`, `rm` and, for
downloads, `sh`, `readlink`, `stat`, `chmod` and `mv`, which every Unix system has.

The names live in the package `email-validation`. The examples below use the nickname `ev`:

```lisp
(defpackage #:my-app
  (:use #:common-lisp)
  (:local-nicknames (#:ev #:email-validation)))

(in-package #:my-app)
```

## Quick start

```lisp
(let* ((client (ev:make-client (uiop:getenv "EV_API_KEY")))
       (result (ev:validate client "accepted@sandbox.email-validation.org")))
  (format t "~a ~a ~a~%" (ev:field result "status") (ev:field result "reason")
          (ev:field result "action"))) ; valid accepted send
```

Every result has one of five statuses: `valid`, `invalid`, `catch_all`, `unknown` or `disposable`. Addresses at
`sandbox.email-validation.org` are free and answer with the reason in their local part (`ev:sandbox-address`).

Keep the API key on your server: read it from the environment, never from source code others can read.

## Client options

```lisp
(defparameter *client*
  (ev:make-client (uiop:getenv "EV_API_KEY")
                  :base-url ev:+eu-base-url+ ; default ev:+default-base-url+
                  :timeout 30                ; seconds, per attempt
                  :max-retries 2             ; retries after the first attempt
                  :max-retry-wait 10))       ; the longest wait before a retry it accepts
```

- `:base-url`: `ev:+default-base-url+` (`https://api.email-validation.org`), or `ev:+eu-base-url+`
  (`https://api-eu.email-validation.org`) for EU data residency: the same API, with addresses validated and stored in
  the EU. Only `https://` (plain `http://` to `localhost`, `127.0.0.1` or `[::1]` for local testing).
- `:timeout` (default 30 s) bounds each attempt. A JSON call (validate, credits, a job's status, ...) must finish
  within it: connecting, sending and reading the whole answer. A file upload or a results download is a transfer: it
  fails only when no byte has moved for that long, so a slow but steady transfer is never cut.
- `:max-retries` (default 2) and `:max-retry-wait` (default 10 s): see "Retries, timeouts and cancellation".
- `:transport`: your own HTTP layer (see "Bring your own HTTP client").

Nothing in a client changes, so make it once and use it from any thread. A missing or malformed key, a base URL that is
not allowed or a timeout that is not positive signals an `ev:argument-error`.

## Validate an address

```lisp
(let* ((result (ev:validate client "accepted@sandbox.email-validation.org"
                            :ip-address "203.0.113.7" ; the sign-up's IP
                            :timeout 10               ; seconds the API may spend (5 to 15)
                            :fresh nil))              ; t: check again instead of reusing a recent result
       (action (ev:field result "action")))
  (cond ((member action '("send" "send_with_caution") :test #'equal)
         (format t "accept~%"))
        ((equal action "remove")
         (format t "refuse: ~a~%" (ev:field result "reason")))
        (t ; retry_later, or a word newer than this SDK
         (format t "no answer for now: accept, and check again later~%"))))
```

The address is always sent in a POST body, never in a URL. `:timeout` here is the time the API may spend; keep the
client's own a few seconds above it.

A result is an object of the API's own fields. `ev:field` reads one (`(ev:field job "counts" "valid")` reads a field of a
field), `ev:fields` gives them all in the API's order, and `ev:to-json` writes it back. True is `t`, false is `nil`, a
list is a vector, and null, for a fact the check did not find out, is `:null`.

## Credits, usage and status

```lisp
(format t "~d credits~%" (ev:field (ev:credits client) "balance"))

(loop for day across (ev:field (ev:usage client :from "2026-10-01" :to "2026-10-31") "items")
      do (format t "~a ~d~%" (ev:field day "date") (ev:field day "credits_used")))

(loop for key across (ev:field (ev:usage client :group-by "key") "items")
      do (format t "~a ~d~%" (ev:field key "key_id") (ev:field key "credits_used")))

(format t "~a~%" (ev:field (ev:status client) "status")) ; operational, degraded or outage
```

## Bulk jobs

```lisp
(let* ((job (ev:bulk-create client :emails '("accepted@sandbox.email-validation.org" "catch_all@sandbox.email-validation.org")))
       (done (ev:bulk-wait client (ev:field job "id")
                           :timeout 3600
                           :on-progress (lambda (job) (format t "~a~%" (ev:field job "status")))))
       (id (ev:field done "id")))
  (if (equal (ev:field done "status") "completed")
      ;; all rows, to a file, streamed: mail only the rows whose ev_action is "send"
      (ev:bulk-download client id "results.csv")
      ;; failed, cancelled or expired; or still ready: it could not start, e.g. insufficient_credits
      ;; (buy credits, then (ev:bulk-start client id))
      (error "job ~a: ~a (~a)" id (ev:field done "status") (ev:field done "error_code"))))
```

Each block creates one job: copy one of them, not several (every create is a new job, and a job that starts uses
credits). Or from a file (a pathname, or its content as a string, bytes or a stream of bytes), reviewed before it starts:

```lisp
(let* ((job (ev:bulk-create client :file #p"customers.csv" :column "email" :start nil))
       (id (ev:field job "id"))
       (deadline (+ (get-universal-time) 600)))
  ;; :start nil: the job is analyzed first, and a start before it is ready answers 409. Ask until it is ready.
  (loop while (and (equal (ev:field job "status") "analyzing") (< (get-universal-time) deadline))
        do (sleep 5)
           (setf job (ev:bulk-get client id)))
  (unless (equal (ev:field job "status") "ready")
    (error "not ready: ~a" (ev:field job "status"))) ; still analyzing, or failed
  (format t "~a: ~d addresses to check~%" id (ev:field job "unique_emails")))
```

Stop here and look at the number: nothing has started, and nothing is charged yet. Starting a list of your own spends
credits, at most one for each address counted. To start it, use the id printed above:

```lisp
(let ((job-id "job_3Fv8QpL2xM7nC1rT9kW4yB")) ; the id printed above
  (ev:bulk-start client job-id)
  (let ((done (ev:bulk-wait client job-id :timeout 3600
                                          :on-progress (lambda (job) (print (ev:field job "processed"))))))
    (when (equal (ev:field done "status") "completed")
      ;; to a file, streamed: the best way for a large list
      (ev:bulk-download client job-id "results.csv"))))
```

`bulk-results` gives the whole file as a string and `call-with-bulk-results` a stream of its bytes, both with a filter,
the columns or a range:

```lisp
(let ((two-statuses (ev:bulk-results client job-id :filter '("valid" "catch_all") :columns "email_only")))
  (format t "~d characters~%" (length two-statuses)))

(ev:call-with-bulk-results (lambda (in) (loop while (read-byte in nil) count t)) client job-id)

(ev:bulk-results client job-id :range "bytes=0-1048575")
```

A job created with `:start nil` is analyzed first and then waits in `ready`: call `bulk-start` once it is `ready` (a
start while it is still `analyzing` answers `409`), then `bulk-wait`, and check the job's status before downloading.
`bulk-wait` also returns a job that waits in `ready` with an `error_code` (its start was refused).

`bulk-download` writes into a new directory beside your file that only you can enter, and moves the file onto the path
once it is complete, replacing what was there (a symbolic link's target is replaced, and the file keeps its permission
bits; a new file is readable only by you). A failed download leaves the path as it was and starts over the next time:
this SDK keeps no partial file. A directory or another non-file at the path is a `file-error` before any request. A
`:range` that the API answers with the whole file (`200`) is refused with an `invalid-request-error`.

## Handle errors

Every failure of a call signals an `ev:email-validation-error` with `ev:error-status` (0 when no answer arrived),
`ev:error-code`, `ev:error-message`, `ev:error-request-id` and `ev:error-retry-after` (whole seconds). Branch on the
class or the code, never on the message.

```lisp
(handler-case (ev:validate client "accepted@sandbox.email-validation.org")
  (ev:insufficient-credits-error ()
    (format t "Buy credits; nothing was charged.~%"))
  (ev:rate-limit-error (e)
    (format t "~:[Wait a few seconds, then retry.~;~:*Retry in ~d seconds.~]~%" (ev:error-retry-after e)))
  (ev:connection-error (e)
    (format t "No answer: ~a~%" (ev:error-code e))) ; connection_error or timeout
  (ev:email-validation-error (e)
    (format t "~a~%" e))) ; the class, the status, the code and the request id
```

Classes: `invalid-request-error` (400, 411, 413 and other 4xx, a malformed job id before any request),
`authentication-error` (401), `insufficient-credits-error` (402), `permission-denied-error` (403), `not-found-error`
(404), `conflict-error` (409), `rate-limit-error` (429), `service-unavailable-error` (503), `server-error` (500, other
5xx, a redirect), `connection-error` (no answer) and `email-validation-error` itself (an answer that is not what the API
sends). A wrong argument, such as an empty results filter, is an `argument-error` before any request.

## Retries, timeouts and cancellation

- A `429` or `503` answer of the API is never charged, so it is retried for every call (except `key_daily_cap`, which
  resets the next day), after its `Retry-After` (seconds or an HTTP date) or else a backoff with jitter (0.25 to 0.5 s,
  then 0.5 to 1 s, doubling up to 4 to 8 s), at most `:max-retries` times and only when the wait is at most
  `:max-retry-wait`.
- A `429` or `503` of something in between (a proxy, a gateway) does not say whether the API got the request: after it
  only a read, and a list with its `Idempotency-Key`, are sent again. A check sent twice could be charged twice.
  Starting a list again yourself is safe: a list that has begun is returned as it is and charged once, so do not cancel
  it because of such an answer.
- Results are taken only from an answer that says `text/csv`. A web page in its place (a company proxy, the sign-in page
  of a hotel network) is an error that names the status and the type, and an older results file stays as it was. If you
  put an HTTP client of your own into the SDK, it has to pass the answer's `Content-Type` on: without it, results are
  refused.
- A call that got no answer (network failure or timeout) is retried only when it is a GET or `ev:bulk-create`. A
  validate, a bulk start or cancel may already have been charged or applied, so it is never sent twice.
- Nothing else is retried (other 4xx, 500, 502, 504).
- `ev:bulk-create` sends an `Idempotency-Key`, the same on every attempt of one call, so a list whose answer was lost
  is sent again and still makes one job, charged once. That key is random and ends with the call. **If your program
  may run twice** (a cron job, a queue, a restart), pass your own `:idempotency-key`, the same for the same list, such
  as the SHA-256 of the file: within 24 hours the API answers with the first job, also when that one failed or was
  canceled. The API does not compare the content: another list of the same size under the same key gets the first job.
  The same key with another size, type or option is an `ev:conflict-error`. A conflict with a `Retry-After` means the
  first upload is still being stored: look for its job before you send the list without that key.
- A bulk upload that still ends in a timeout or connection error may have created the job (and, unless `:start` was
  `nil`, charged it). Call it again with the same key of your own; without one, look first under **Bulk lists** in the
  dashboard (`/app/bulk/`, where an API job is an "Untitled list" with its upload time). A webhook cannot tell you: an
  API job sends `bulk.completed` or `bulk.failed` only to the endpoint passed as `:webhook-endpoint-id`, and only when
  it ends.
- Every call takes `:request-timeout`, seconds in place of the client's `:timeout`. There is no cancellation, as Common
  Lisp has no standard for it: bound a call with a short timeout instead.

```lisp
(ev:credits client :request-timeout 5)
```

Every call blocks its thread. To run several at once, use the threads of your Lisp or a bulk job.

## Verify webhooks

```lisp
(defun handle (body headers)
  "BODY: the request body exactly as received. HEADERS: an alist, a plist or a hash table of names to values."
  (handler-case
      (let* ((event (ev:verify-webhook body headers (uiop:getenv "EV_WEBHOOK_SECRET")))
             (type (ev:field event "type")))
        (cond ((member type '("bulk.completed" "bulk.failed") :test #'equal)
               (format t "~a has ended~%" (ev:field event "data" "job_id")))
              ((equal type "credits.low")
               (format t "~d credits left~%" (ev:field event "data" "balance"))))
        ;; else "Send test" in the dashboard, or a newer event
        204)
    (ev:webhook-verification-error () 400)))
```

A failed check signals a `webhook-verification-error` with a fixed message. The timestamp may be at most `:tolerance`
(default 300 seconds) from now. Retries reuse the `webhook-id` header: deduplicate on it, and answer 2xx quickly.
`ev:sign-webhook` signs a body to test your endpoint locally.

## Constants

```lisp
(format t "~{~a ~}~%" ev:*statuses*)                 ; valid invalid catch_all unknown disposable
(print (assoc "valid" ev:*reasons-by-status* :test #'string=)) ; the reasons of a status
(print (ev:reason-status "no_mailbox"))              ; "invalid"
(print (ev:reason-action "no_mailbox"))              ; "remove"
(print (ev:sandbox-address "catch_all"))             ; "catch_all@sandbox.email-validation.org"
```

Also `*reasons*`, `*actions*`, `*smtp-providers*`, `*bulk-job-statuses*`, `*terminal-bulk-job-statuses*`,
`*bulk-job-error-codes*`, `*error-codes*`, `*client-error-codes*` and `*webhook-events*`, and `+default-base-url+`,
`+eu-base-url+`, `+sandbox-domain+` and `+default-webhook-tolerance+`.

## Bring your own HTTP client

A transport is a function from a request to a response, for example on an HTTP library of your Lisp or for tests:

```lisp
;; a transport for your tests, which sends nothing
(let ((client (ev:make-client "test"
                              :transport (lambda (request)
                                           (declare (ignorable request))
                                           (ev:make-response 200 :headers '(("Content-Type" . "application/json"))
                                                                 :body "{\"balance\": 5}")))))
  (assert (= 5 (ev:field (ev:credits client) "balance"))))
```

`ev:request-method`, `-url`, `-headers` (an alist), `-body` (bytes, the pathname of a file to send, or `nil`),
`-timeout`, `-transfer-p` and `-drain` read the request. Signal an `ev:transport-failure` when no answer arrived, with
`:timeout-p t` when it took too long. The SDK does the retries. A transport of your own must never follow redirects (the
key must not travel to another host), never retry by itself, send every non-GET request on a fresh connection that is not
reused, close a connection whose answer it did not read to the end, and keep to the request's timeout itself.

The built-in one runs one `curl` process for each attempt (`ev:*curl-program*`), without your `.curlrc`. The key, the
URL and a body held in memory reach it in files only you can read, deleted right after. A file you pass as a pathname is
read where it is and stays there. None of them is ever on a command line.

## Privacy

The API key travels only in the `Authorization` header: never in a URL, a log line, an error message, or the printed
form of the client or a request. Checked addresses and file contents are never in an error. The SDK writes nothing to
standard output and has no telemetry.

## Licence

MIT, see LICENSE.
