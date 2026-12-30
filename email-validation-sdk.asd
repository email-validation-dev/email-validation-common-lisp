;;;; The Common Lisp SDK of the email-validation.org API: portable code, no library beyond ASDF's own UIOP.

(asdf:defsystem "email-validation-sdk"
  :description "Official Common Lisp client for the email-validation.org email validation API."
  :homepage "https://email-validation.org/docs/sdks/common-lisp/"
  :author "email-validation.org <support@email-validation.org>"
  :license "MIT"
  :version "1.0.2"
  :depends-on ("uiop")
  :pathname "src/"
  :serial t
  :components ((:file "package")
               (:file "vocabulary")
               (:file "octets")
               (:file "json")
               (:file "conditions")
               (:file "transport")
               (:file "client")
               (:file "bulk")
               (:file "webhooks")))
