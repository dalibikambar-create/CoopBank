;; CoopBank Banking Services Contract
;; Handles deposits, loans, and financial operations for the cooperative banking DAO

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INSUFFICIENT-FUNDS (err u201))
(define-constant ERR-LOAN-NOT-FOUND (err u202))
(define-constant ERR-LOAN-NOT-APPROVED (err u203))
(define-constant ERR-REPAYMENT-FAILED (err u204))
(define-constant ERR-INVALID-AMOUNT (err u205))
(define-constant ERR-ACCOUNT-NOT-FOUND (err u206))
(define-constant ERR-LOAN-ALREADY-REPAID (err u207))
(define-constant ERR-NOT-MEMBER (err u208))
(define-constant ERR-INSUFFICIENT-COLLATERAL (err u209))

;; System constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MINIMUM-LOAN-AMOUNT u100000) ;; 0.1 STX minimum loan
(define-constant MAXIMUM-LOAN-AMOUNT u100000000) ;; 100 STX maximum loan
(define-constant BASE-INTEREST-RATE u500) ;; 5% annual interest rate (500 basis points)
(define-constant LOAN-TERM-BLOCKS u144000) ;; ~1000 days in blocks
(define-constant COLLATERAL-RATIO u150) ;; 150% collateral requirement

;; Loan status constants
(define-constant LOAN-PENDING u1)
(define-constant LOAN-APPROVED u2)
(define-constant LOAN-DISBURSED u3)
(define-constant LOAN-REPAID u4)
(define-constant LOAN-DEFAULTED u5)

;; Data variables
(define-data-var next-loan-id uint u1)
(define-data-var total-loans uint u0)
(define-data-var total-pool-funds uint u0)
(define-data-var total-interest-earned uint u0)
(define-data-var next-account-id uint u1)
(define-data-var default-interest-rate uint BASE-INTEREST-RATE)

;; Account management
(define-map accounts principal {
  account-id: uint,
  balance: uint,
  total-deposited: uint,
  total-withdrawn: uint,
  interest-earned: uint,
  last-activity: uint,
  account-status: uint
})

;; Loan management
(define-map loans uint {
  borrower: principal,
  amount: uint,
  collateral-amount: uint,
  interest-rate: uint,
  loan-term: uint,
  disbursement-date: uint,
  repayment-due: uint,
  amount-repaid: uint,
  interest-paid: uint,
  status: uint,
  approved-by-votes: uint
})

;; Transaction history
(define-map transactions uint {
  account: principal,
  transaction-type: uint, ;; 1=deposit, 2=withdrawal, 3=loan, 4=repayment
  amount: uint,
  timestamp: uint,
  description: (string-utf8 100)
})

;; Interest calculations
(define-map interest-records { account: principal, period: uint } {
  principal-amount: uint,
  interest-earned: uint,
  period-start: uint,
  period-end: uint
})

;; Loan collateral tracking
(define-map collateral-deposits principal uint)

;; Pool statistics
(define-map pool-stats (string-ascii 20) uint)

;; Events for transparency
(define-private (emit-deposit (account principal) (amount uint))
  (print { event: "deposit", account: account, amount: amount, timestamp: stacks-block-height })
)

(define-private (emit-withdrawal (account principal) (amount uint))
  (print { event: "withdrawal", account: account, amount: amount, timestamp: stacks-block-height })
)

(define-private (emit-loan-disbursed (loan-id uint) (borrower principal) (amount uint))
  (print { event: "loan-disbursed", loan-id: loan-id, borrower: borrower, amount: amount, timestamp: stacks-block-height })
)

(define-private (emit-loan-repaid (loan-id uint) (borrower principal) (amount uint))
  (print { event: "loan-repaid", loan-id: loan-id, borrower: borrower, amount: amount, timestamp: stacks-block-height })
)

;; Read-only functions
(define-read-only (get-account-info (account principal))
  (map-get? accounts account)
)

(define-read-only (get-loan-info (loan-id uint))
  (map-get? loans loan-id)
)

(define-read-only (get-account-balance (account principal))
  (match (map-get? accounts account)
    account-data (get balance account-data)
    u0
  )
)

(define-read-only (get-collateral-balance (account principal))
  (default-to u0 (map-get? collateral-deposits account))
)

(define-read-only (get-pool-statistics)
  {
    total-pool-funds: (var-get total-pool-funds),
    total-loans: (var-get total-loans),
    total-interest-earned: (var-get total-interest-earned),
    current-interest-rate: (var-get default-interest-rate)
  }
)

(define-read-only (calculate-loan-interest (principal-amount uint) (interest-rate uint) (blocks-elapsed uint))
  ;; Simple interest calculation: (Principal * Rate * Time) / (100 * blocks-per-year)
  (/ (* (* principal-amount interest-rate) blocks-elapsed) (* u10000 u52560)) ;; ~365 days in blocks
)

(define-read-only (get-required-collateral (loan-amount uint))
  (/ (* loan-amount COLLATERAL-RATIO) u100)
)

;; Open account for new member
(define-public (open-account)
  (let ((account-id (var-get next-account-id)))
    ;; Check if account already exists
    (asserts! (is-none (map-get? accounts tx-sender)) ERR-NOT-AUTHORIZED)
    
    ;; Create new account
    (map-set accounts tx-sender {
      account-id: account-id,
      balance: u0,
      total-deposited: u0,
      total-withdrawn: u0,
      interest-earned: u0,
      last-activity: stacks-block-height,
      account-status: u1
    })
    
    ;; Update counter
    (var-set next-account-id (+ account-id u1))
    
    (ok account-id)
  )
)

;; Deposit funds into cooperative pool
(define-public (deposit (amount uint))
  (let ((account-data (unwrap! (map-get? accounts tx-sender) ERR-ACCOUNT-NOT-FOUND)))
    ;; Validate amount
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update account balance
    (map-set accounts tx-sender (merge account-data {
      balance: (+ (get balance account-data) amount),
      total-deposited: (+ (get total-deposited account-data) amount),
      last-activity: stacks-block-height
    }))
    
    ;; Update pool funds
    (var-set total-pool-funds (+ (var-get total-pool-funds) amount))
    
    ;; Record transaction
    (record-transaction tx-sender u1 amount u"Deposit to cooperative pool")
    
    ;; Emit event
    (emit-deposit tx-sender amount)
    
    (ok true)
  )
)

;; Withdraw funds from account
(define-public (withdraw (amount uint))
  (let ((account-data (unwrap! (map-get? accounts tx-sender) ERR-ACCOUNT-NOT-FOUND)))
    ;; Check sufficient balance
    (asserts! (>= (get balance account-data) amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Check pool has sufficient funds
    (asserts! (>= (var-get total-pool-funds) amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Update account balance
    (map-set accounts tx-sender (merge account-data {
      balance: (- (get balance account-data) amount),
      total-withdrawn: (+ (get total-withdrawn account-data) amount),
      last-activity: stacks-block-height
    }))
    
    ;; Update pool funds
    (var-set total-pool-funds (- (var-get total-pool-funds) amount))
    
    ;; Transfer STX back to member
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    ;; Record transaction
    (record-transaction tx-sender u2 amount u"Withdrawal from cooperative")
    
    ;; Emit event
    (emit-withdrawal tx-sender amount)
    
    (ok true)
  )
)

;; Request a loan from the cooperative
(define-public (request-loan (amount uint) (collateral-amount uint) (loan-term uint))
  (let ((loan-id (var-get next-loan-id))
        (interest-rate (var-get default-interest-rate))
        (required-collateral (get-required-collateral amount))
        (repayment-due (+ stacks-block-height loan-term)))
    
    ;; Validate loan amount
    (asserts! (and (>= amount MINIMUM-LOAN-AMOUNT) (<= amount MAXIMUM-LOAN-AMOUNT)) ERR-INVALID-AMOUNT)
    
    ;; Check collateral requirement
    (asserts! (>= collateral-amount required-collateral) ERR-INSUFFICIENT-COLLATERAL)
    
    ;; Check pool has sufficient funds
    (asserts! (>= (var-get total-pool-funds) amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer collateral to contract
    (try! (stx-transfer? collateral-amount tx-sender (as-contract tx-sender)))
    
    ;; Record collateral
    (map-set collateral-deposits tx-sender (+ (get-collateral-balance tx-sender) collateral-amount))
    
    ;; Create loan record
    (map-set loans loan-id {
      borrower: tx-sender,
      amount: amount,
      collateral-amount: collateral-amount,
      interest-rate: interest-rate,
      loan-term: loan-term,
      disbursement-date: u0,
      repayment-due: repayment-due,
      amount-repaid: u0,
      interest-paid: u0,
      status: LOAN-PENDING,
      approved-by-votes: u0
    })
    
    ;; Update counters
    (var-set next-loan-id (+ loan-id u1))
    (var-set total-loans (+ (var-get total-loans) u1))
    
    ;; Record transaction
    (record-transaction tx-sender u3 amount u"Loan request submitted")
    
    (ok loan-id)
  )
)

;; Approve and disburse loan (after governance approval)
(define-public (approve-loan (loan-id uint) (approval-votes uint))
  (let ((loan-data (unwrap! (map-get? loans loan-id) ERR-LOAN-NOT-FOUND)))
    ;; Only contract owner can approve loans (in practice, this would be called after governance)
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    ;; Check loan is pending
    (asserts! (is-eq (get status loan-data) LOAN-PENDING) ERR-LOAN-NOT-APPROVED)
    
    ;; Check pool has sufficient funds
    (asserts! (>= (var-get total-pool-funds) (get amount loan-data)) ERR-INSUFFICIENT-FUNDS)
    
    ;; Update loan status
    (map-set loans loan-id (merge loan-data {
      status: LOAN-DISBURSED,
      disbursement-date: stacks-block-height,
      approved-by-votes: approval-votes
    }))
    
    ;; Transfer loan amount to borrower
    (try! (as-contract (stx-transfer? (get amount loan-data) tx-sender (get borrower loan-data))))
    
    ;; Update pool funds
    (var-set total-pool-funds (- (var-get total-pool-funds) (get amount loan-data)))
    
    ;; Record transaction
    (record-transaction (get borrower loan-data) u3 (get amount loan-data) u"Loan disbursed")
    
    ;; Emit event
    (emit-loan-disbursed loan-id (get borrower loan-data) (get amount loan-data))
    
    (ok true)
  )
)

;; Repay loan
(define-public (repay-loan (loan-id uint) (repayment-amount uint))
  (let ((loan-data (unwrap! (map-get? loans loan-id) ERR-LOAN-NOT-FOUND))
        (blocks-elapsed (- stacks-block-height (get disbursement-date loan-data)))
        (interest-due (calculate-loan-interest (get amount loan-data) (get interest-rate loan-data) blocks-elapsed))
        (total-due (+ (get amount loan-data) interest-due))
        (remaining-balance (- total-due (get amount-repaid loan-data))))
    
    ;; Only borrower can repay
    (asserts! (is-eq tx-sender (get borrower loan-data)) ERR-NOT-AUTHORIZED)
    
    ;; Check loan is disbursed
    (asserts! (is-eq (get status loan-data) LOAN-DISBURSED) ERR-LOAN-NOT-APPROVED)
    
    ;; Validate repayment amount
    (asserts! (> repayment-amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer repayment to contract
    (try! (stx-transfer? repayment-amount tx-sender (as-contract tx-sender)))
    
    ;; Calculate how much goes to principal vs interest
    (let ((interest-payment (if (<= repayment-amount interest-due) repayment-amount interest-due))
          (principal-payment (- repayment-amount interest-payment)))
      
      ;; Update loan record
      (map-set loans loan-id (merge loan-data {
        amount-repaid: (+ (get amount-repaid loan-data) principal-payment),
        interest-paid: (+ (get interest-paid loan-data) interest-payment),
        status: (if (>= (+ (get amount-repaid loan-data) principal-payment) (get amount loan-data)) LOAN-REPAID LOAN-DISBURSED)
      }))
      
      ;; Update pool funds
      (var-set total-pool-funds (+ (var-get total-pool-funds) repayment-amount))
      (var-set total-interest-earned (+ (var-get total-interest-earned) interest-payment))
      
      ;; If loan fully repaid, return collateral
      (if (>= (+ (get amount-repaid loan-data) principal-payment) (get amount loan-data))
          (begin
            (try! (as-contract (stx-transfer? (get collateral-amount loan-data) tx-sender (get borrower loan-data))))
            (map-set collateral-deposits (get borrower loan-data) (- (get-collateral-balance (get borrower loan-data)) (get collateral-amount loan-data)))
          )
          true
      )
      
      ;; Record transaction
      (record-transaction tx-sender u4 repayment-amount u"Loan repayment")
      
      ;; Emit event
      (emit-loan-repaid loan-id tx-sender repayment-amount)
      
      (ok true)
    )
  )
)

;; Calculate and distribute interest to depositors
(define-public (distribute-interest (recipient principal) (interest-amount uint))
  (let ((account-data (unwrap! (map-get? accounts recipient) ERR-ACCOUNT-NOT-FOUND)))
    ;; Only contract owner can distribute interest
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    ;; Check sufficient interest earned
    (asserts! (>= (var-get total-interest-earned) interest-amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Update account with interest
    (map-set accounts recipient (merge account-data {
      balance: (+ (get balance account-data) interest-amount),
      interest-earned: (+ (get interest-earned account-data) interest-amount),
      last-activity: stacks-block-height
    }))
    
    ;; Reduce available interest
    (var-set total-interest-earned (- (var-get total-interest-earned) interest-amount))
    
    (ok true)
  )
)

;; Private function to record transactions
(define-private (record-transaction (account principal) (tx-type uint) (amount uint) (description (string-utf8 100)))
  (let ((tx-id (+ (var-get total-loans) (var-get next-account-id))))
    (map-set transactions tx-id {
      account: account,
      transaction-type: tx-type,
      amount: amount,
      timestamp: stacks-block-height,
      description: description
    })
  )
)

;; Update interest rate (admin function)
(define-public (set-interest-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set default-interest-rate new-rate)
    (ok true)
  )
)

;; Emergency function to handle defaulted loans
(define-public (handle-loan-default (loan-id uint))
  (let ((loan-data (unwrap! (map-get? loans loan-id) ERR-LOAN-NOT-FOUND)))
    ;; Only contract owner can handle defaults
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    ;; Check loan is past due
    (asserts! (> stacks-block-height (get repayment-due loan-data)) ERR-NOT-AUTHORIZED)
    
    ;; Mark as defaulted
    (map-set loans loan-id (merge loan-data { status: LOAN-DEFAULTED }))
    
    ;; Collateral is kept by the cooperative to cover loss
    ;; (collateral already transferred to contract)
    
    (ok true)
  )
)

