#lang racket/base

;; CAN interface discovery (Linux).
;;
;; /sys/class/net/<name>/type carries the interface's ARPHRD_* number;
;; CAN interfaces (physical and virtual) report ARPHRD_CAN (280). Pure
;; filesystem reads: no FFI, and the answer is empty off Linux.

(require racket/contract
         racket/string
         "private/platform.rkt")

(provide (contract-out [can-interfaces (-> (listof string?))]))

(define arphrd-can 280)

(define (can-interface? sys-dir)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (call-with-input-file (build-path sys-dir "type")
      (lambda (in)
        (string->number (string-trim (read-line in)))))))

;; Names of the system's CAN interfaces (can0, vcan0, ...). Empty off
;; Linux or when /sys is unavailable; it is a discovery helper, not a
;; gate --- opening an interface does not require it to be listed here.
(define (can-interfaces)
  (cond
    [(not (linux?)) '()]
    [(not (directory-exists? "/sys/class/net")) '()]
    [else
     (for/list ([d (in-list (directory-list "/sys/class/net"))]
                #:when (eq? (can-interface? (build-path "/sys/class/net" d)) arphrd-can))
       (path->string d))]))
