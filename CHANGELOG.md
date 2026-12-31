# Changelog

All notable changes to the Common Lisp SDK (`email-validation-sdk`). The format follows [Keep a
Changelog](https://keepachangelog.com/en/1.1.0/) and the SDK uses [Semantic Versioning](https://semver.org/): a new
vocabulary value, option or operation is a minor release; a removed or renamed public symbol is a major one.

## [1.0.3] - 2026-12-31

### Security

- Security fixes. Please update to 1.0.3.

## [1.0.2] - 2026-12-30

### Changed

- The README's first bulk example waits for the job, saves the results and stops with an error when the job did not
  complete. It also says how to load ASDF in a script, and that the SDK ran on SBCL. Only the version number changes
  in the code.

## [1.0.1] - 2026-12-30

### Fixed

- The README's first example switches into its package with `in-package`, so the examples after it find the nickname `ev`.
  Only the version number changes in the code.

## [1.0.0]

The first version. Portable Common Lisp for Unix systems, on the `curl` command.

### Added

- `make-client`, `validate`, `credits`, `usage` and `status`.
- `bulk-create` from a list or a file, `bulk-get`, `bulk-start`, `bulk-cancel`, `bulk-wait`, `bulk-results`,
  `call-with-bulk-results` and `bulk-download`.
- `email-validation-error` and its classes, one for each kind of failure.
- `verify-webhook` and `sign-webhook` (the Standard Webhooks scheme).
- The API's words as lists: `*statuses*`, `*reasons*`, `*actions*` and more.
- A transport is a function, so you can bring your own HTTP client. The built-in one never follows redirects.
- `ev:bulk-create` sends an `Idempotency-Key`, the same on every attempt of one call, so a list sent again after a
  lost answer makes one job and is charged once. It is retried after a network failure or a timeout, and after a `409`
  with `Retry-After` (the first upload is still being stored). `:idempotency-key` sets your own key, for a program
  that may run twice.
