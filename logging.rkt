#lang racket/base

;; Pluggable logging for the canbus package.
;;
;; All modules log through the "canbus" logger topic, so applications can
;; route, filter or silence the transport with Racket's standard logger
;; facilities. Library code must never print directly.

(require racket/contract
         racket/format)

(provide current-canbus-logger
         canbus-log-debug
         canbus-log-info
         canbus-log-warning
         canbus-log-error)

(define canbus-logger
  (make-logger 'canbus #f))

;; Parameter controlling which logger receives canbus diagnostics.
;; Applications may replace it (e.g. with their application logger) to
;; aggregate transport logs.
(define current-canbus-logger
  (make-parameter canbus-logger (lambda (v) (or (logger? v) (eq? v #f)))))

(define (canbus-log level fmt . args)
  (define lg (current-canbus-logger))
  (when lg
    (log-message lg level
                 (string->symbol (format "~a" (logger-name lg)))
                 (apply format fmt args) #f)))

(define (canbus-log-debug fmt . args) (apply canbus-log 'debug fmt args))
(define (canbus-log-info fmt . args) (apply canbus-log 'info fmt args))
(define (canbus-log-warning fmt . args) (apply canbus-log 'warning fmt args))
(define (canbus-log-error fmt . args) (apply canbus-log 'error fmt args))
