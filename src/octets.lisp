;;;; Bytes: UTF-8, SHA-256 (FIPS 180-4), HMAC (RFC 2104) and strict base64 (RFC 4648), in portable Common Lisp.

(in-package #:email-validation)

(deftype octets () '(simple-array (unsigned-byte 8) (*)))

(defun make-octets (size)
  (make-array size :element-type '(unsigned-byte 8) :initial-element 0))

(defun as-octets (bytes)
  "BYTES, any vector of them, as a simple array."
  (if (typep bytes 'octets) bytes (coerce bytes 'octets)))

(defun make-buffer (size)
  (make-array size :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))

(defun utf-8-octets (string)
  "STRING in UTF-8. A Lisp whose characters are UTF-16 units keeps a high code point as two of them: they are one here."
  (let ((out (make-buffer (length string))) (i 0))
    (flet ((put (byte) (vector-push-extend byte out)))
      (loop while (< i (length string))
            do (let ((code (char-code (char string i))))
                 (incf i)
                 (when (and (<= #xD800 code #xDBFF) (< i (length string)))
                   (let ((low (char-code (char string i))))
                     (when (<= #xDC00 low #xDFFF)
                       (setf code (+ #x10000 (ash (- code #xD800) 10) (- low #xDC00)))
                       (incf i))))
                 (when (<= #xD800 code #xDFFF)
                   (setf code #xFFFD))  ; half of a pair is no character
                 (cond ((< code #x80) (put code))
                       ((< code #x800) (put (logior #xC0 (ash code -6))) (put (logior #x80 (logand code #x3F))))
                       ((< code #x10000)
                        (put (logior #xE0 (ash code -12)))
                        (put (logior #x80 (logand (ash code -6) #x3F)))
                        (put (logior #x80 (logand code #x3F))))
                       (t
                        (put (logior #xF0 (ash code -18)))
                        (put (logior #x80 (logand (ash code -12) #x3F)))
                        (put (logior #x80 (logand (ash code -6) #x3F)))
                        (put (logior #x80 (logand code #x3F))))))))
    (as-octets out)))

(defun write-code-point (code out)
  (if (and (>= code #x10000) (<= char-code-limit #x10000))
      (let ((rest (- code #x10000)))
        (write-char (code-char (+ #xD800 (ash rest -10))) out)
        (write-char (code-char (+ #xDC00 (logand rest #x3FF))) out))
      (write-char (code-char code) out)))

(defun utf-8-string (bytes)
  "The text of UTF-8 BYTES; nil when they are not valid UTF-8."
  (let ((i 0) (end (length bytes)))
    (with-output-to-string (out)
      (loop while (< i end)
            do (let ((byte (aref bytes i)))
                 (incf i)
                 (multiple-value-bind (more code least)
                     (cond ((< byte #x80) (values 0 byte 0))
                           ((<= #xC2 byte #xDF) (values 1 (logand byte #x1F) #x80))
                           ((<= #xE0 byte #xEF) (values 2 (logand byte #x0F) #x800))
                           ((<= #xF0 byte #xF4) (values 3 (logand byte #x07) #x10000))
                           (t (return-from utf-8-string nil)))
                   (dotimes (n more)
                     (unless (and (< i end) (= (logand (aref bytes i) #xC0) #x80))
                       (return-from utf-8-string nil))
                     (setf code (logior (ash code 6) (logand (aref bytes i) #x3F)))
                     (incf i))
                   (when (or (< code least) (<= #xD800 code #xDFFF) (> code #x10FFFF))
                     (return-from utf-8-string nil))
                   (write-code-point code out)))))))

(defparameter *sha-256-constants*
  (coerce '(#x428a2f98 #x71374491 #xb5c0fbcf #xe9b5dba5 #x3956c25b #x59f111f1 #x923f82a4 #xab1c5ed5
            #xd807aa98 #x12835b01 #x243185be #x550c7dc3 #x72be5d74 #x80deb1fe #x9bdc06a7 #xc19bf174
            #xe49b69c1 #xefbe4786 #x0fc19dc6 #x240ca1cc #x2de92c6f #x4a7484aa #x5cb0a9dc #x76f988da
            #x983e5152 #xa831c66d #xb00327c8 #xbf597fc7 #xc6e00bf3 #xd5a79147 #x06ca6351 #x14292967
            #x27b70a85 #x2e1b2138 #x4d2c6dfc #x53380d13 #x650a7354 #x766a0abb #x81c2c92e #x92722c85
            #xa2bfe8a1 #xa81a664b #xc24b8b70 #xc76c51a3 #xd192e819 #xd6990624 #xf40e3585 #x106aa070
            #x19a4c116 #x1e376c08 #x2748774c #x34b0bcb5 #x391c0cb3 #x4ed8aa4a #x5b9cca4f #x682e6ff3
            #x748f82ee #x78a5636f #x84c87814 #x8cc70208 #x90befffa #xa4506ceb #xbef9a3f7 #xc67178f2)
          'vector))

(defun sha-256 (bytes)
  "The SHA-256 digest of BYTES."
  (let* ((size (length bytes))
         (padded (make-octets (* 64 (ceiling (+ size 9) 64))))
         (state (list #x6a09e667 #xbb67ae85 #x3c6ef372 #xa54ff53a #x510e527f #x9b05688c #x1f83d9ab #x5be0cd19))
         (w (make-array 64)))
    (replace padded bytes)
    (setf (aref padded size) #x80)
    (dotimes (i 8)
      (setf (aref padded (- (length padded) 1 i)) (ldb (byte 8 (* 8 i)) (* 8 size))))
    (flet ((rotate (x n) (logior (ash x (- n)) (ldb (byte 32 0) (ash x (- 32 n)))))
           (add (&rest numbers) (ldb (byte 32 0) (apply #'+ numbers))))
      (loop for start from 0 below (length padded) by 64
            do (dotimes (i 16)
                 (setf (aref w i)
                       (loop for k below 4
                             for word = (aref padded (+ start (* 4 i)))
                               then (logior (ash word 8) (aref padded (+ start (* 4 i) k)))
                             finally (return word))))
               (loop for i from 16 below 64
                     for a = (aref w (- i 15))
                     for b = (aref w (- i 2))
                     do (setf (aref w i)
                              (add (aref w (- i 16)) (aref w (- i 7))
                                   (logxor (rotate a 7) (rotate a 18) (ash a -3))
                                   (logxor (rotate b 17) (rotate b 19) (ash b -10)))))
               (destructuring-bind (a b c d e f g h) state
                 (dotimes (i 64)
                   (let ((t1 (add h (logxor (rotate e 6) (rotate e 11) (rotate e 25))
                                  (logxor (logand e f) (logandc1 e g))
                                  (aref *sha-256-constants* i) (aref w i)))
                         (t2 (add (logxor (rotate a 2) (rotate a 13) (rotate a 22))
                                  (logxor (logand a b) (logand a c) (logand b c)))))
                     (setf h g g f f e e (add d t1) d c c b b a a (add t1 t2))))
                 (setf state (mapcar #'add state (list a b c d e f g h))))))
    (let ((digest (make-octets 32)))
      (loop for word in state
            for at from 0 by 4
            do (dotimes (k 4)
                 (setf (aref digest (+ at k)) (ldb (byte 8 (* 8 (- 3 k))) word))))
      digest)))

(defun join-octets (&rest parts)
  (let ((out (make-octets (reduce #'+ parts :key #'length))) (at 0))
    (dolist (part parts out)
      (replace out part :start1 at)
      (incf at (length part)))))

(defun hmac-sha-256 (key bytes)
  (let ((block (make-octets 64)))
    (replace block (if (> (length key) 64) (sha-256 key) key))
    (flet ((pad (x) (map 'octets (lambda (byte) (logxor byte x)) block)))
      (sha-256 (join-octets (pad #x5c) (sha-256 (join-octets (pad #x36) bytes)))))))

(defun same-octets-p (a b)
  "Compares in a time that does not depend on where they differ (the lengths are no secret)."
  (and (= (length a) (length b))
       (let ((difference 0))
         (dotimes (i (length a) (zerop difference))
           (setf difference (logior difference (logxor (aref a i) (aref b i))))))))

(defparameter *base64-alphabet* "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

(defun base64-encode (bytes)
  (with-output-to-string (out)
    (loop with size = (length bytes)
          for at from 0 below size by 3
          for bits = (loop for k below 3
                           sum (if (< (+ at k) size) (ash (aref bytes (+ at k)) (* 8 (- 2 k))) 0))
          do (dotimes (k 4)
               (write-char (if (> (+ at k) size)
                               #\=
                               (char *base64-alphabet* (ldb (byte 6 (* 6 (- 3 k))) bits)))
                           out)))))

(defun base64-decode (text)
  "The bytes of TEXT, which must be standard base64 with its padding and nothing else; else nil."
  (let* ((size (length text))
         (padding (- size (or (position #\= text :test-not #'char= :from-end t) -1) 1)))
    (when (and (zerop (mod size 4)) (<= padding 2)
               (every (lambda (c) (find c *base64-alphabet*)) (subseq text 0 (- size padding))))
      (let ((out (make-buffer size)))
        (loop for at from 0 below size by 4
              for bits = (loop for k below 4
                               sum (ash (or (position (char text (+ at k)) *base64-alphabet*) 0) (* 6 (- 3 k))))
              do (loop for k from 2 downto 0
                       do (vector-push-extend (ldb (byte 8 (* 8 k)) bits) out)))
        (as-octets (subseq out 0 (- (length out) padding)))))))
