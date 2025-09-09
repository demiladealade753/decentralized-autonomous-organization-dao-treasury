;; Proposal Voting Smart Contract for DAO Treasury
;; Simplified version with essential governance functionality

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u404))
(define-constant ERR-INVALID-PARAMETERS (err u400))
(define-constant ERR-VOTING-ENDED (err u410))
(define-constant ERR-ALREADY-VOTED (err u409))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))

;; Proposal status
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-APPROVED u2)
(define-constant STATUS-REJECTED u3)
(define-constant STATUS-EXECUTED u4)

;; Voting parameters
(define-constant MIN-VOTING-PERIOD u144)
(define-constant APPROVAL-THRESHOLD u60)
(define-constant MIN-PROPOSAL-DEPOSIT u1000000)

;; Data Variables
(define-data-var next-proposal-id uint u1)
(define-data-var total-proposals uint u0)
(define-data-var total-voters uint u0)

;; Data Maps
(define-map proposals uint {
    title: (string-ascii 256),
    description: (string-ascii 1024),
    proposer: principal,
    amount-requested: uint,
    recipient: principal,
    voting-end-block: uint,
    votes-for: uint,
    votes-against: uint,
    status: uint,
    deposit-paid: uint
})

(define-map voters principal {
    voting-power: uint,
    is-registered: bool
})

(define-map proposal-votes { proposal-id: uint, voter: principal } {
    vote-direction: bool,
    vote-weight: uint
})

;; Private Functions
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT-OWNER))

(define-private (is-registered-voter (voter principal))
    (default-to false (get is-registered (map-get? voters voter))))

(define-private (get-voting-power (voter principal))
    (default-to u0 (get voting-power (map-get? voters voter))))

(define-private (has-voted (proposal-id uint) (voter principal))
    (is-some (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })))

(define-private (is-voting-active (proposal-id uint))
    (match (map-get? proposals proposal-id)
        proposal
        (and (is-eq (get status proposal) STATUS-ACTIVE)
             (<= block-height (get voting-end-block proposal)))
        false))

;; Read-only Functions
(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals proposal-id))

(define-read-only (get-voter-info (voter principal))
    (map-get? voters voter))

(define-read-only (get-contract-stats)
    {
        total-proposals: (var-get total-proposals),
        total-voters: (var-get total-voters),
        next-proposal-id: (var-get next-proposal-id)
    })

(define-read-only (can-execute (proposal-id uint))
    (match (map-get? proposals proposal-id)
        proposal
        (let ((total-votes (+ (get votes-for proposal) (get votes-against proposal))))
            (and (is-eq (get status proposal) STATUS-ACTIVE)
                 (> block-height (get voting-end-block proposal))
                 (> total-votes u0)
                 (>= (/ (* (get votes-for proposal) u100) total-votes) APPROVAL-THRESHOLD)))
        false))

;; Public Functions
(define-public (register-voter (voting-power uint))
    (begin
        (asserts! (not (is-registered-voter tx-sender)) ERR-ALREADY-VOTED)
        (asserts! (> voting-power u0) ERR-INVALID-PARAMETERS)
        (map-set voters tx-sender {
            voting-power: voting-power,
            is-registered: true
        })
        (var-set total-voters (+ (var-get total-voters) u1))
        (ok true)))

(define-public (create-proposal
    (title (string-ascii 256))
    (description (string-ascii 1024))
    (amount-requested uint)
    (recipient principal)
    (voting-period uint)
    )
    (let ((proposal-id (var-get next-proposal-id)))
    (begin
        (asserts! (> (len title) u0) ERR-INVALID-PARAMETERS)
        (asserts! (> (len description) u0) ERR-INVALID-PARAMETERS)
        (asserts! (> amount-requested u0) ERR-INVALID-PARAMETERS)
        (asserts! (>= voting-period MIN-VOTING-PERIOD) ERR-INVALID-PARAMETERS)
        (asserts! (is-registered-voter tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (>= (stx-get-balance tx-sender) MIN-PROPOSAL-DEPOSIT) ERR-INSUFFICIENT-FUNDS)
        ;; Transfer deposit
        (try! (stx-transfer? MIN-PROPOSAL-DEPOSIT tx-sender (as-contract tx-sender)))
        ;; Create proposal
        (map-set proposals proposal-id {
            title: title,
            description: description,
            proposer: tx-sender,
            amount-requested: amount-requested,
            recipient: recipient,
            voting-end-block: (+ block-height voting-period),
            votes-for: u0,
            votes-against: u0,
            status: STATUS-ACTIVE,
            deposit-paid: MIN-PROPOSAL-DEPOSIT
        })
        (var-set next-proposal-id (+ proposal-id u1))
        (var-set total-proposals (+ (var-get total-proposals) u1))
        (ok proposal-id))))

(define-public (cast-vote (proposal-id uint) (vote-for bool))
    (let (
        (voter-power (get-voting-power tx-sender))
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    )
    (begin
        (asserts! (is-registered-voter tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-voting-active proposal-id) ERR-VOTING-ENDED)
        (asserts! (not (has-voted proposal-id tx-sender)) ERR-ALREADY-VOTED)
        (asserts! (> voter-power u0) ERR-INVALID-PARAMETERS)
        ;; Record vote
        (map-set proposal-votes { proposal-id: proposal-id, voter: tx-sender } {
            vote-direction: vote-for,
            vote-weight: voter-power
        })
        ;; Update proposal counts
        (map-set proposals proposal-id (merge proposal {
            votes-for: (if vote-for (+ (get votes-for proposal) voter-power) (get votes-for proposal)),
            votes-against: (if vote-for (get votes-against proposal) (+ (get votes-against proposal) voter-power))
        }))
        (ok true))))

(define-public (execute-proposal (proposal-id uint))
    (let ((proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND)))
    (begin
        (asserts! (can-execute proposal-id) ERR-INVALID-PARAMETERS)
        ;; Mark as executed
        (map-set proposals proposal-id (merge proposal { status: STATUS-EXECUTED }))
        ;; Return deposit to proposer
        (try! (as-contract (stx-transfer? (get deposit-paid proposal) tx-sender (get proposer proposal))))
        (ok proposal-id))))

(define-public (cancel-proposal (proposal-id uint))
    (let ((proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND)))
    (begin
        (asserts! (or (is-contract-owner) (is-eq tx-sender (get proposer proposal))) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-INVALID-PARAMETERS)
        (map-set proposals proposal-id (merge proposal { status: STATUS-REJECTED }))
        ;; Return deposit
        (try! (as-contract (stx-transfer? (get deposit-paid proposal) tx-sender (get proposer proposal))))
        (ok true))))

