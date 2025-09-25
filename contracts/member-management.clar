;; CoopBank Member Management Contract
;; Handles member registration, governance, and voting for the cooperative banking DAO

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ALREADY-MEMBER (err u101))
(define-constant ERR-NOT-MEMBER (err u102))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u103))
(define-constant ERR-VOTING-ENDED (err u104))
(define-constant ERR-ALREADY-VOTED (err u105))
(define-constant ERR-INSUFFICIENT-DEPOSIT (err u106))
(define-constant ERR-INVALID-PROPOSAL (err u107))
(define-constant ERR-MEMBER-SUSPENDED (err u108))

;; System constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MINIMUM-DEPOSIT u1000000) ;; 1 STX minimum deposit
(define-constant VOTING-PERIOD u144) ;; ~24 hours in blocks
(define-constant QUORUM-PERCENTAGE u51) ;; 51% quorum required

;; Member status constants
(define-constant MEMBER-ACTIVE u1)
(define-constant MEMBER-SUSPENDED u2)
(define-constant MEMBER-INACTIVE u3)

;; Proposal types
(define-constant PROPOSAL-LOAN-APPROVAL u1)
(define-constant PROPOSAL-POLICY-CHANGE u2)
(define-constant PROPOSAL-MEMBER-ACTION u3)
(define-constant PROPOSAL-BUDGET-ALLOCATION u4)

;; Data variables
(define-data-var next-member-id uint u1)
(define-data-var total-members uint u0)
(define-data-var active-members uint u0)
(define-data-var next-proposal-id uint u1)
(define-data-var total-proposals uint u0)
(define-data-var cooperative-treasury uint u0)
(define-data-var membership-fee uint u100000) ;; 0.1 STX membership fee

;; Member registry
(define-map members principal {
  member-id: uint,
  status: uint,
  join-date: uint,
  deposit-amount: uint,
  voting-power: uint,
  proposals-submitted: uint,
  votes-cast: uint,
  reputation-score: uint
})

;; Proposal management
(define-map proposals uint {
  proposer: principal,
  title: (string-utf8 100),
  description: (string-utf8 500),
  proposal-type: uint,
  target-member: (optional principal),
  amount-requested: uint,
  votes-for: uint,
  votes-against: uint,
  votes-abstain: uint,
  voting-deadline: uint,
  executed: bool,
  approved: bool
})

;; Vote tracking
(define-map votes { proposal-id: uint, voter: principal } {
  vote-choice: uint, ;; 1=for, 2=against, 3=abstain
  voting-power: uint,
  timestamp: uint
})

;; Member deposits tracking
(define-map member-deposits principal uint)

;; Governance settings
(define-map governance-settings (string-ascii 20) uint)

;; Events for transparency
(define-private (emit-member-joined (member principal) (member-id uint))
  (print { event: "member-joined", member: member, member-id: member-id, timestamp: stacks-block-height })
)

(define-private (emit-proposal-created (proposal-id uint) (proposer principal) (title (string-utf8 100)))
  (print { event: "proposal-created", proposal-id: proposal-id, proposer: proposer, title: title, timestamp: stacks-block-height })
)

(define-private (emit-vote-cast (proposal-id uint) (voter principal) (vote-choice uint))
  (print { event: "vote-cast", proposal-id: proposal-id, voter: voter, vote-choice: vote-choice, timestamp: stacks-block-height })
)

;; Read-only functions
(define-read-only (get-member-info (member principal))
  (map-get? members member)
)

(define-read-only (get-proposal-info (proposal-id uint))
  (map-get? proposals proposal-id)
)

(define-read-only (get-vote-info (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-member-deposit (member principal))
  (default-to u0 (map-get? member-deposits member))
)

(define-read-only (is-member (member principal))
  (is-some (map-get? members member))
)

(define-read-only (is-active-member (member principal))
  (match (map-get? members member)
    member-data (is-eq (get status member-data) MEMBER-ACTIVE)
    false
  )
)

(define-read-only (get-cooperative-stats)
  {
    total-members: (var-get total-members),
    active-members: (var-get active-members),
    total-proposals: (var-get total-proposals),
    treasury: (var-get cooperative-treasury),
    membership-fee: (var-get membership-fee)
  }
)

(define-read-only (calculate-quorum-threshold)
  (/ (* (var-get active-members) QUORUM-PERCENTAGE) u100)
)

;; Join the cooperative as a new member
(define-public (join-cooperative (deposit-amount uint))
  (let ((member-id (var-get next-member-id))
        (membership-fee-amount (var-get membership-fee)))
    
    ;; Check if already a member
    (asserts! (not (is-member tx-sender)) ERR-ALREADY-MEMBER)
    
    ;; Check minimum deposit
    (asserts! (>= deposit-amount MINIMUM-DEPOSIT) ERR-INSUFFICIENT-DEPOSIT)
    
    ;; Transfer deposit + membership fee to contract
    (try! (stx-transfer? (+ deposit-amount membership-fee-amount) tx-sender (as-contract tx-sender)))
    
    ;; Register member
    (map-set members tx-sender {
      member-id: member-id,
      status: MEMBER-ACTIVE,
      join-date: stacks-block-height,
      deposit-amount: deposit-amount,
      voting-power: u1,
      proposals-submitted: u0,
      votes-cast: u0,
      reputation-score: u100
    })
    
    ;; Track member deposit separately
    (map-set member-deposits tx-sender deposit-amount)
    
    ;; Update counters
    (var-set next-member-id (+ member-id u1))
    (var-set total-members (+ (var-get total-members) u1))
    (var-set active-members (+ (var-get active-members) u1))
    (var-set cooperative-treasury (+ (var-get cooperative-treasury) membership-fee-amount))
    
    ;; Emit event
    (emit-member-joined tx-sender member-id)
    
    (ok member-id)
  )
)

;; Submit a proposal for member voting
(define-public (submit-proposal (title (string-utf8 100)) (description (string-utf8 500)) (proposal-type uint) (target-member (optional principal)) (amount-requested uint))
  (let ((proposal-id (var-get next-proposal-id))
        (voting-deadline (+ stacks-block-height VOTING-PERIOD)))
    
    ;; Only active members can submit proposals
    (asserts! (is-active-member tx-sender) ERR-NOT-MEMBER)
    
    ;; Validate proposal type
    (asserts! (<= proposal-type PROPOSAL-BUDGET-ALLOCATION) ERR-INVALID-PROPOSAL)
    
    ;; Create proposal
    (map-set proposals proposal-id {
      proposer: tx-sender,
      title: title,
      description: description,
      proposal-type: proposal-type,
      target-member: target-member,
      amount-requested: amount-requested,
      votes-for: u0,
      votes-against: u0,
      votes-abstain: u0,
      voting-deadline: voting-deadline,
      executed: false,
      approved: false
    })
    
    ;; Update counters
    (var-set next-proposal-id (+ proposal-id u1))
    (var-set total-proposals (+ (var-get total-proposals) u1))
    
    ;; Update member stats
    (match (map-get? members tx-sender)
      member-data (map-set members tx-sender (merge member-data {
                     proposals-submitted: (+ (get proposals-submitted member-data) u1)
                   }))
      false
    )
    
    ;; Emit event
    (emit-proposal-created proposal-id tx-sender title)
    
    (ok proposal-id)
  )
)

;; Cast vote on a proposal
(define-public (cast-vote (proposal-id uint) (vote-choice uint))
  (let ((proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
        (member-data (unwrap! (map-get? members tx-sender) ERR-NOT-MEMBER)))
    
    ;; Check member is active
    (asserts! (is-eq (get status member-data) MEMBER-ACTIVE) ERR-MEMBER-SUSPENDED)
    
    ;; Check voting period
    (asserts! (< stacks-block-height (get voting-deadline proposal)) ERR-VOTING-ENDED)
    
    ;; Check if already voted
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    
    ;; Validate vote choice (1=for, 2=against, 3=abstain)
    (asserts! (and (>= vote-choice u1) (<= vote-choice u3)) ERR-INVALID-PROPOSAL)
    
    ;; Record vote
    (map-set votes { proposal-id: proposal-id, voter: tx-sender } {
      vote-choice: vote-choice,
      voting-power: (get voting-power member-data),
      timestamp: stacks-block-height
    })
    
    ;; Update proposal vote counts
    (let ((updated-proposal (if (is-eq vote-choice u1)
                               (merge proposal { votes-for: (+ (get votes-for proposal) (get voting-power member-data)) })
                               (if (is-eq vote-choice u2)
                                   (merge proposal { votes-against: (+ (get votes-against proposal) (get voting-power member-data)) })
                                   (merge proposal { votes-abstain: (+ (get votes-abstain proposal) (get voting-power member-data)) })))))
      (map-set proposals proposal-id updated-proposal)
    )
    
    ;; Update member vote count
    (map-set members tx-sender (merge member-data {
      votes-cast: (+ (get votes-cast member-data) u1)
    }))
    
    ;; Emit event
    (emit-vote-cast proposal-id tx-sender vote-choice)
    
    (ok true)
  )
)

;; Execute a proposal after voting period
(define-public (execute-proposal (proposal-id uint))
  (let ((proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
        (total-votes (+ (+ (get votes-for proposal) (get votes-against proposal)) (get votes-abstain proposal)))
        (quorum-threshold (calculate-quorum-threshold)))
    
    ;; Only active members can execute proposals
    (asserts! (is-active-member tx-sender) ERR-NOT-MEMBER)
    
    ;; Check voting period ended
    (asserts! (>= stacks-block-height (get voting-deadline proposal)) ERR-VOTING-ENDED)
    
    ;; Check not already executed
    (asserts! (not (get executed proposal)) ERR-INVALID-PROPOSAL)
    
    ;; Check quorum reached
    (asserts! (>= total-votes quorum-threshold) ERR-INVALID-PROPOSAL)
    
    ;; Determine if approved (simple majority of votes cast)
    (let ((approved (> (get votes-for proposal) (get votes-against proposal))))
      
      ;; Mark as executed
      (map-set proposals proposal-id (merge proposal {
        executed: true,
        approved: approved
      }))
      
      ;; Execute proposal actions if approved
      (if approved
          (try! (execute-proposal-action proposal-id proposal))
          true)
      
      (ok approved)
    )
  )
)

;; Private function to execute proposal actions
(define-private (execute-proposal-action (proposal-id uint) (proposal { proposer: principal, title: (string-utf8 100), description: (string-utf8 500), proposal-type: uint, target-member: (optional principal), amount-requested: uint, votes-for: uint, votes-against: uint, votes-abstain: uint, voting-deadline: uint, executed: bool, approved: bool }))
  (let ((proposal-type (get proposal-type proposal)))
    ;; Different actions based on proposal type
    (if (is-eq proposal-type PROPOSAL-BUDGET-ALLOCATION)
        (begin
          ;; Transfer funds from treasury if sufficient
          (if (>= (var-get cooperative-treasury) (get amount-requested proposal))
              (begin
                (var-set cooperative-treasury (- (var-get cooperative-treasury) (get amount-requested proposal)))
                (try! (as-contract (stx-transfer? (get amount-requested proposal) tx-sender (get proposer proposal))))
                (ok true)
              )
              (ok true) ;; Insufficient funds, but proposal still considered executed
          )
        )
        (if (is-eq proposal-type PROPOSAL-MEMBER-ACTION)
            (begin
              ;; Handle member actions (suspension, etc.)
              (match (get target-member proposal)
                target-principal (begin
                                   (match (map-get? members target-principal)
                                     member-data (map-set members target-principal (merge member-data { status: MEMBER-SUSPENDED }))
                                     false
                                   )
                                   (ok true)
                                 )
                (ok true)
              )
            )
            (ok true) ;; Other proposal types handled separately
        )
    )
  )
)

;; Update member status (admin function)
(define-public (update-member-status (member principal) (new-status uint))
  (let ((member-data (unwrap! (map-get? members member) ERR-NOT-MEMBER)))
    ;; Only contract owner can update status
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    ;; Update active member count
    (if (and (is-eq (get status member-data) MEMBER-ACTIVE) (not (is-eq new-status MEMBER-ACTIVE)))
        (var-set active-members (- (var-get active-members) u1))
        (if (and (not (is-eq (get status member-data) MEMBER-ACTIVE)) (is-eq new-status MEMBER-ACTIVE))
            (var-set active-members (+ (var-get active-members) u1))
            true
        )
    )
    
    ;; Update member status
    (map-set members member (merge member-data { status: new-status }))
    
    (ok true)
  )
)

;; Withdraw member deposit (when leaving cooperative)
(define-public (withdraw-deposit)
  (let ((member-data (unwrap! (map-get? members tx-sender) ERR-NOT-MEMBER))
        (deposit-amount (get-member-deposit tx-sender)))
    
    ;; Only inactive members can withdraw
    (asserts! (is-eq (get status member-data) MEMBER-INACTIVE) ERR-NOT-AUTHORIZED)
    
    ;; Transfer deposit back to member
    (try! (as-contract (stx-transfer? deposit-amount tx-sender tx-sender)))
    
    ;; Remove member deposit record
    (map-delete member-deposits tx-sender)
    
    (ok deposit-amount)
  )
)

;; Administrative function to set membership fee
(define-public (set-membership-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set membership-fee new-fee)
    (ok true)
  )
)

