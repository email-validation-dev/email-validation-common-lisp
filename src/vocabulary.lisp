;;;; The words of the API. In results every word is a string, so one that the API adds later reaches you as it is.

(in-package #:email-validation)

(defparameter +version+ "1.0.3" "The version of this SDK, sent in the User-Agent header.")
(defparameter +default-base-url+ "https://api.email-validation.org")
(defparameter +eu-base-url+ "https://api-eu.email-validation.org"
  "EU data residency: the same API, validated and stored in the EU.")
(defparameter +sandbox-domain+ "sandbox.email-validation.org")
(defparameter +default-webhook-tolerance+ 300 "Seconds a delivery's timestamp may be from now.")

(defparameter *statuses*
  '("valid" "invalid" "catch_all" "unknown" "disposable")
  "A result's status.")

(defparameter *reasons-by-status*
  '(("valid" "accepted" "alias" "normalized" "low_engagement" "high_engagement" "trusted_catch_all" "ai_agent"
      "role_account" "abuse_linked" "suppressed" "trap_pattern" "spamtrap" "complainer")
    ("invalid" "no_mailbox" "no_inbound_mail" "invalid_syntax" "likely_typo" "no_dns" "mailbox_full" "unroutable"
      "unspecified")
    ("catch_all" "catch_all" "role_catch_all" "forwarding_domain")
    ("unknown" "server_unavailable" "temporary_error" "greylisted" "anti_spam_block" "timeout" "internal_error")
    ("disposable" "disposable"))
  "Why a result has its status: each status with its reasons.")

(defparameter *reasons*
  '("accepted" "alias" "normalized" "low_engagement" "high_engagement" "trusted_catch_all" "ai_agent" "role_account"
    "abuse_linked" "suppressed" "trap_pattern" "spamtrap" "complainer" "no_mailbox" "no_inbound_mail"
    "invalid_syntax" "likely_typo" "no_dns" "mailbox_full" "unroutable" "unspecified" "catch_all" "role_catch_all"
    "forwarding_domain" "disposable" "server_unavailable" "temporary_error" "greylisted" "anti_spam_block" "timeout"
    "internal_error")
  "Every reason, the ones of `unknown` last.")

(defparameter *actions*
  '("send" "send_with_caution" "remove" "retry_later")
  "What to do with an address.")

(defparameter *reasons-by-action*
  '(("send" "accepted" "alias" "normalized" "high_engagement" "trusted_catch_all")
    ("send_with_caution" "low_engagement" "ai_agent" "role_account" "catch_all" "role_catch_all" "forwarding_domain")
    ("remove" "abuse_linked" "suppressed" "trap_pattern" "spamtrap" "complainer" "no_mailbox" "no_inbound_mail"
      "invalid_syntax" "likely_typo" "no_dns" "mailbox_full" "unroutable" "unspecified" "disposable")
    ("retry_later" "server_unavailable" "temporary_error" "greylisted" "anti_spam_block" "timeout" "internal_error"))
  "The one action of each reason.")

(defparameter *smtp-providers*
  '("google" "microsoft" "yahoo" "apple" "zoho" "proton" "fastmail" "gmx" "yandex" "mailru" "amazon" "mimecast"
    "proofpoint" "barracuda" "other"))

(defparameter *bulk-job-statuses*
  '("analyzing" "ready" "queued" "running" "cancelling" "finalizing" "completed" "failed" "cancelled" "expired")
  "Where a bulk job stands.")

(defparameter *terminal-bulk-job-statuses*
  '("completed" "failed" "cancelled" "expired")
  "A job in one of these never changes again.")

(defparameter *bulk-job-error-codes*
  '("invalid_csv" "too_many_rows" "empty_file" "email_column_not_found" "upload_missing" "pipeline_mismatch"
    "missing_results" "internal_error" "insufficient_credits" "upstream_capacity" "account_suspended" "billing_hold"
    "invalid_key" "forbidden_scope" "key_daily_cap" "upload_expired")
  "Why a job failed, or waits in `ready`.")

(defparameter *error-codes*
  '("invalid_request" "unauthorized" "insufficient_credits" "forbidden" "forbidden_origin" "not_found" "conflict"
    "length_required" "payload_too_large" "rate_limited" "abuse_throttled" "key_daily_cap" "internal_error"
    "service_unavailable" "upstream_capacity")
  "The API's error codes, in the API's order.")

(defparameter *client-error-codes*
  '("connection_error" "timeout" "unexpected_response" "aborted")
  "The SDK's own error codes.")

(defparameter *webhook-events*
  '("bulk.completed" "bulk.failed" "credits.low" "credits.expiring" "webhook.test"))

(defun wordp (word list)
  (and (stringp word) (member word list :test #'string=) t))

(defun statusp (word)
  "Whether WORD is one of the five statuses."
  (wordp word *statuses*))

(defun reasonp (word)
  "Whether WORD is a reason this version of the SDK knows."
  (wordp word *reasons*))

(defun reason-status (reason)
  "The status a reason belongs to; nil for a reason this SDK does not know."
  (first (find-if (lambda (entry) (wordp reason (rest entry))) *reasons-by-status*)))

(defun reason-action (reason)
  "The action of a reason; nil for a reason this SDK does not know."
  (first (find-if (lambda (entry) (wordp reason (rest entry))) *reasons-by-action*)))

(defun sandbox-address (reason)
  "The free test address that answers this reason."
  (format nil "~a@~a" reason +sandbox-domain+))
