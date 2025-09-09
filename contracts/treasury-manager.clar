;; Treasury Manager Smart Contract
;; Manages DAO treasury funds with multi-signature security and automated execution

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-INVALID-PARAMETERS (err u400))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u404))
(define-constant ERR-EXECUTION-FAILED (err u410))
(define-constant ERR-DAILY-LIMIT-EXCEEDED (err u411))
(define-constant ERR-EMERGENCY-PAUSED (err u412))

;; Treasury configuration
(define-constant MAX-DAILY-WITHDRAWAL u10000000000) ;; 10,000 STX
(define-constant EMERGENCY-RESERVE-PERCENTAGE u20) ;; 20% emergency reserve
(define-constant MIN-TREASURY-BALANCE u1000000000) ;; 1,000 STX minimum

;; Data variables
(define-data-var total-treasury-balance uint u0)
(define-data-var daily-withdrawal-used uint u0)
(define-data-var last-withdrawal-reset-block uint u0)
(define-data-var emergency-paused bool false)
(define-data-var total-executed-proposals uint u0)

;; Treasury management maps
(define-map authorized-signers principal bool)
(define-map proposal-executions uint {
    executed-block: uint,
    amount: uint,
    recipient: principal,
    executor: principal
})

(define-map budget-categories (string-ascii 64) {
    allocated-amount: uint,
    spent-amount: uint,
    max-single-payment: uint,
    is-active: bool
})

(define-map daily-spending-tracker uint uint) ;; block-day -> amount spent

;; Private functions
(define-private (is-authorized-signer)
    (or (is-eq tx-sender CONTRACT-OWNER)
        (default-to false (map-get? authorized-signers tx-sender))))

(define-private (get-current-day)
    (/ block-height u144)) ;; Approximate blocks per day

(define-private (reset-daily-limits-if-needed)
    (let ((current-day (get-current-day)))
        (if (> current-day (get-current-day))
            (var-set daily-withdrawal-used u0)
            true)))

(define-private (can-withdraw (amount uint))
    (let (
        (current-balance (var-get total-treasury-balance))
        (emergency-reserve (/ (* current-balance EMERGENCY-RESERVE-PERCENTAGE) u100))
        (available-balance (- current-balance emergency-reserve))
        (current-daily-used (var-get daily-withdrawal-used))
    )
    (and
        (not (var-get emergency-paused))
        (>= available-balance amount)
        (<= (+ current-daily-used amount) MAX-DAILY-WITHDRAWAL)
        (>= (- current-balance amount) MIN-TREASURY-BALANCE))))

;; Read-only functions
(define-read-only (get-treasury-balance)
    (var-get total-treasury-balance))

(define-read-only (get-available-balance)
    (let (
        (current-balance (var-get total-treasury-balance))
        (emergency-reserve (/ (* current-balance EMERGENCY-RESERVE-PERCENTAGE) u100))
    )
    (- current-balance emergency-reserve)))

(define-read-only (get-daily-withdrawal-remaining)
    (let ((current-used (var-get daily-withdrawal-used)))
        (if (<= current-used MAX-DAILY-WITHDRAWAL)
            (- MAX-DAILY-WITHDRAWAL current-used)
            u0)))

(define-read-only (get-treasury-stats)
    {
        total-balance: (var-get total-treasury-balance),
        available-balance: (get-available-balance),
        daily-remaining: (get-daily-withdrawal-remaining),
        emergency-paused: (var-get emergency-paused),
        executed-proposals: (var-get total-executed-proposals)
    })

(define-read-only (get-proposal-execution (proposal-id uint))
    (map-get? proposal-executions proposal-id))

(define-read-only (is-signer-authorized (signer principal))
    (or (is-eq signer CONTRACT-OWNER)
        (default-to false (map-get? authorized-signers signer))))

;; Public functions
(define-public (fund-treasury (amount uint))
    (begin
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (var-set total-treasury-balance (+ (var-get total-treasury-balance) amount))
        (ok amount)))

(define-public (execute-proposal-payment 
    (proposal-id uint)
    (recipient principal)
    (amount uint)
    (category (string-ascii 64))
    )
    (begin
        (asserts! (is-authorized-signer) ERR-NOT-AUTHORIZED)
        (asserts! (can-withdraw amount) ERR-INSUFFICIENT-FUNDS)
        (asserts! (> amount u0) ERR-INVALID-PARAMETERS)
        
        ;; Reset daily limits if needed
        (reset-daily-limits-if-needed)
        
        ;; Execute payment
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        
        ;; Update tracking
        (var-set total-treasury-balance (- (var-get total-treasury-balance) amount))
        (var-set daily-withdrawal-used (+ (var-get daily-withdrawal-used) amount))
        (var-set total-executed-proposals (+ (var-get total-executed-proposals) u1))
        
        ;; Record execution
        (map-set proposal-executions proposal-id {
            executed-block: block-height,
            amount: amount,
            recipient: recipient,
            executor: tx-sender
        })
        
        ;; Update category spending
        (match (map-get? budget-categories category)
            category-data
            (map-set budget-categories category (merge category-data {
                spent-amount: (+ (get spent-amount category-data) amount)
            }))
            true) ;; Category doesn't exist, skip update
        
        (ok proposal-id)))

(define-public (emergency-pause)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set emergency-paused true)
        (ok true)))

(define-public (emergency-resume)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set emergency-paused false)
        (ok true)))

(define-public (add-authorized-signer (signer principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (map-set authorized-signers signer true)
        (ok true)))

(define-public (remove-authorized-signer (signer principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (map-delete authorized-signers signer)
        (ok true)))

(define-public (set-budget-category 
    (category (string-ascii 64))
    (allocated-amount uint)
    (max-single-payment uint)
    )
    (begin
        (asserts! (is-authorized-signer) ERR-NOT-AUTHORIZED)
        (asserts! (> allocated-amount u0) ERR-INVALID-PARAMETERS)
        (asserts! (<= max-single-payment allocated-amount) ERR-INVALID-PARAMETERS)
        
        (map-set budget-categories category {
            allocated-amount: allocated-amount,
            spent-amount: u0,
            max-single-payment: max-single-payment,
            is-active: true
        })
        (ok true)))

(define-public (emergency-withdrawal (amount uint) (recipient principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (<= amount (var-get total-treasury-balance)) ERR-INSUFFICIENT-FUNDS)
        
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        (var-set total-treasury-balance (- (var-get total-treasury-balance) amount))
        (ok amount)))

(define-public (batch-execute-payments 
    (payments (list 10 { proposal-id: uint, recipient: principal, amount: uint, category: (string-ascii 64) }))
    )
    (begin
        (asserts! (is-authorized-signer) ERR-NOT-AUTHORIZED)
        (asserts! (not (var-get emergency-paused)) ERR-EMERGENCY-PAUSED)
        
        (fold execute-single-payment payments (ok u0))))

;; Helper function for batch execution
(define-private (execute-single-payment 
    (payment { proposal-id: uint, recipient: principal, amount: uint, category: (string-ascii 64) })
    (prev-result (response uint uint))
    )
    (match prev-result
        success-count
        (match (execute-proposal-payment 
            (get proposal-id payment)
            (get recipient payment)
            (get amount payment)
            (get category payment))
            success (ok (+ success-count u1))
            error (err error))
        error (err error)))

;; Multi-signature withdrawal (simplified)
(define-public (multi-sig-withdrawal 
    (amount uint)
    (recipient principal)
    (signer-1 principal)
    (signer-2 principal)
    )
    (begin
        ;; Verify multiple signers
        (asserts! (is-signer-authorized signer-1) ERR-NOT-AUTHORIZED)
        (asserts! (is-signer-authorized signer-2) ERR-NOT-AUTHORIZED)
        (asserts! (not (is-eq signer-1 signer-2)) ERR-INVALID-PARAMETERS)
        (asserts! (can-withdraw amount) ERR-INSUFFICIENT-FUNDS)
        
        ;; Execute withdrawal
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        (var-set total-treasury-balance (- (var-get total-treasury-balance) amount))
        (ok amount)))


;; title: treasury-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

