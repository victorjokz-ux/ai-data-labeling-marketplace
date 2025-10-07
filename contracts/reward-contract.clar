;; Reward Contract
;; Smart contract to distribute tokens to users who complete verified labeling tasks
;; Handles reward distribution, validator payments, and reputation-based bonuses

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u400))
(define-constant ERR-NOT-FOUND (err u401))
(define-constant ERR-INVALID-INPUT (err u402))
(define-constant ERR-INSUFFICIENT-BALANCE (err u403))
(define-constant ERR-UNAUTHORIZED (err u404))
(define-constant ERR-ALREADY-CLAIMED (err u405))
(define-constant ERR-NOT-VALIDATED (err u406))
(define-constant ERR-INSUFFICIENT-FUNDS (err u407))
(define-constant ERR-PAYMENT-FAILED (err u408))
(define-constant ERR-INVALID-AMOUNT (err u409))

;; Reward tier constants
(define-constant TIER-BRONZE u1)
(define-constant TIER-SILVER u2)
(define-constant TIER-GOLD u3)
(define-constant TIER-PLATINUM u4)

;; Bonus multiplier constants
(define-constant BRONZE-MULTIPLIER u100) ;; 1.0x
(define-constant SILVER-MULTIPLIER u110) ;; 1.1x
(define-constant GOLD-MULTIPLIER u125) ;; 1.25x
(define-constant PLATINUM-MULTIPLIER u150) ;; 1.5x

;; Quality bonus thresholds
(define-constant EXCELLENT-THRESHOLD u90)
(define-constant GOOD-THRESHOLD u80)
(define-constant ACCEPTABLE-THRESHOLD u70)

;; Data Variables
(define-data-var total-rewards-distributed uint u0)
(define-data-var validator-reward-percentage uint u10) ;; 10% for validators
(define-data-var quality-bonus-percentage uint u15) ;; 15% bonus for excellent work
(define-data-var platform-reserve uint u0)
(define-data-var minimum-withdrawal-amount uint u1000)
(define-data-var reward-pool-balance uint u0)

;; Data Maps
(define-map reward-claims
  { task-id: uint, labeler: principal }
  {
    base-reward: uint,
    quality-bonus: uint,
    reputation-multiplier: uint,
    total-reward: uint,
    claimed-height: uint,
    claimed: bool,
    validator-approved: bool
  }
)

(define-map validator-payments
  { task-id: uint, validator: principal }
  {
    validation-fee: uint,
    performance-bonus: uint,
    total-payment: uint,
    payment-height: uint,
    claimed: bool
  }
)

(define-map user-balances
  { user: principal }
  {
    available-balance: uint,
    total-earned: uint,
    total-withdrawn: uint,
    pending-rewards: uint,
    locked-funds: uint,
    last-activity: uint
  }
)

(define-map user-tier-info
  { user: principal }
  {
    current-tier: uint,
    tier-points: uint,
    next-tier-requirement: uint,
    tier-upgrade-height: uint,
    tier-benefits-active: bool
  }
)

(define-map reward-history
  { user: principal, reward-index: uint }
  {
    task-id: uint,
    reward-amount: uint,
    reward-type: (string-ascii 20),
    timestamp: uint,
    quality-score: uint
  }
)

(define-map escrow-accounts
  { task-id: uint }
  {
    total-deposited: uint,
    rewards-allocated: uint,
    validator-fees: uint,
    remaining-balance: uint,
    creator: principal,
    active: bool
  }
)

(define-map bonus-campaigns
  { campaign-id: uint }
  {
    name: (string-ascii 50),
    bonus-percentage: uint,
    start-height: uint,
    end-height: uint,
    task-type-filter: (optional uint),
    active: bool,
    total-budget: uint,
    spent-amount: uint
  }
)

;; Public Functions

;; Distribute rewards to labeler for completed task
(define-public (distribute-reward 
    (task-id uint)
    (labeler principal)
    (base-reward uint)
    (quality-score uint)
    (validated bool)
  )
  (let (
    (user-tier (get-user-tier-info labeler))
    (tier-multiplier (get-tier-multiplier (get current-tier user-tier)))
    (quality-bonus (calculate-quality-bonus base-reward quality-score))
    (reputation-bonus (calculate-reputation-bonus base-reward (get current-tier user-tier)))
    (total-reward (+ base-reward quality-bonus reputation-bonus))
    (escrow-info (unwrap! (map-get? escrow-accounts { task-id: task-id }) ERR-NOT-FOUND))
  )
    ;; Validations
    (asserts! validated ERR-NOT-VALIDATED)
    (asserts! (>= (get remaining-balance escrow-info) total-reward) ERR-INSUFFICIENT-FUNDS)
    (asserts! (is-none (map-get? reward-claims { task-id: task-id, labeler: labeler })) ERR-ALREADY-CLAIMED)
    
    ;; Create reward claim record
    (map-set reward-claims
      { task-id: task-id, labeler: labeler }
      {
        base-reward: base-reward,
        quality-bonus: quality-bonus,
        reputation-multiplier: reputation-bonus,
        total-reward: total-reward,
        claimed-height: stacks-block-height,
        claimed: false,
        validator-approved: validated
      }
    )
    
    ;; Update user balance
    (unwrap-panic (update-user-balance labeler total-reward "earn"))
    
    ;; Update escrow account
    (map-set escrow-accounts
      { task-id: task-id }
      (merge escrow-info {
        rewards-allocated: (+ (get rewards-allocated escrow-info) total-reward),
        remaining-balance: (- (get remaining-balance escrow-info) total-reward)
      })
    )
    
    ;; Update total rewards distributed
    (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) total-reward))
    
    ;; Update user tier progress
    (unwrap-panic (update-tier-progress labeler total-reward quality-score))
    
    ;; Record reward history
    (unwrap-panic (record-reward-history labeler task-id total-reward "task-completion" quality-score))
    
    (ok total-reward)
  )
)

;; Claim accumulated rewards
(define-public (claim-rewards (task-id uint))
  (let (
    (claim-info (unwrap! (map-get? reward-claims { task-id: task-id, labeler: tx-sender }) ERR-NOT-FOUND))
    (user-balance (get-user-balance tx-sender))
  )
    ;; Validations
    (asserts! (not (get claimed claim-info)) ERR-ALREADY-CLAIMED)
    (asserts! (get validator-approved claim-info) ERR-NOT-VALIDATED)
    (asserts! (>= (get total-reward claim-info) (var-get minimum-withdrawal-amount)) ERR-INVALID-AMOUNT)
    
    ;; Transfer reward to user
    (try! (as-contract (stx-transfer? (get total-reward claim-info) tx-sender tx-sender)))
    
    ;; Update claim record
    (map-set reward-claims
      { task-id: task-id, labeler: tx-sender }
      (merge claim-info { claimed: true })
    )
    
    ;; Update user balance
    (unwrap-panic (update-user-balance tx-sender (get total-reward claim-info) "withdraw"))
    
    (ok (get total-reward claim-info))
  )
)

;; Pay validator for validation work
(define-public (pay-validator 
    (task-id uint)
    (validator principal)
    (base-fee uint)
    (performance-score uint)
  )
  (let (
    (performance-bonus (/ (* base-fee performance-score) u100))
    (total-payment (+ base-fee performance-bonus))
    (escrow-info (unwrap! (map-get? escrow-accounts { task-id: task-id }) ERR-NOT-FOUND))
  )
    ;; Validations
    (asserts! (>= (get remaining-balance escrow-info) total-payment) ERR-INSUFFICIENT-FUNDS)
    (asserts! (is-none (map-get? validator-payments { task-id: task-id, validator: validator })) ERR-ALREADY-CLAIMED)
    
    ;; Create validator payment record
    (map-set validator-payments
      { task-id: task-id, validator: validator }
      {
        validation-fee: base-fee,
        performance-bonus: performance-bonus,
        total-payment: total-payment,
        payment-height: stacks-block-height,
        claimed: false
      }
    )
    
    ;; Update user balance
    (unwrap-panic (update-user-balance validator total-payment "earn"))
    
    ;; Update escrow account
    (map-set escrow-accounts
      { task-id: task-id }
      (merge escrow-info {
        validator-fees: (+ (get validator-fees escrow-info) total-payment),
        remaining-balance: (- (get remaining-balance escrow-info) total-payment)
      })
    )
    
    ;; Record payment history
    (unwrap-panic (record-reward-history validator task-id total-payment "validation" performance-score))
    
    (ok total-payment)
  )
)

;; Claim validator payment
(define-public (claim-validator-payment (task-id uint))
  (let (
    (payment-info (unwrap! (map-get? validator-payments { task-id: task-id, validator: tx-sender }) ERR-NOT-FOUND))
  )
    ;; Validations
    (asserts! (not (get claimed payment-info)) ERR-ALREADY-CLAIMED)
    
    ;; Transfer payment to validator
    (try! (as-contract (stx-transfer? (get total-payment payment-info) tx-sender tx-sender)))
    
    ;; Update payment record
    (map-set validator-payments
      { task-id: task-id, validator: tx-sender }
      (merge payment-info { claimed: true })
    )
    
    ;; Update user balance
    (unwrap-panic (update-user-balance tx-sender (get total-payment payment-info) "withdraw"))
    
    (ok (get total-payment payment-info))
  )
)

;; Create escrow account for task
(define-public (create-escrow (task-id uint) (total-amount uint))
  (begin
    (asserts! (>= (stx-get-balance tx-sender) total-amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (is-none (map-get? escrow-accounts { task-id: task-id })) ERR-ALREADY-CLAIMED)
    
    ;; Transfer funds to contract
    (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
    
    ;; Create escrow account
    (map-set escrow-accounts
      { task-id: task-id }
      {
        total-deposited: total-amount,
        rewards-allocated: u0,
        validator-fees: u0,
        remaining-balance: total-amount,
        creator: tx-sender,
        active: true
      }
    )
    
    ;; Update reward pool balance
    (var-set reward-pool-balance (+ (var-get reward-pool-balance) total-amount))
    
    (ok task-id)
  )
)

;; Withdraw available balance
(define-public (withdraw-balance (amount uint))
  (let (
    (user-balance (get-user-balance tx-sender))
  )
    ;; Validations
    (asserts! (>= amount (var-get minimum-withdrawal-amount)) ERR-INVALID-AMOUNT)
    (asserts! (>= (get available-balance user-balance) amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer amount to user
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    ;; Update user balance
    (unwrap-panic (update-user-balance tx-sender amount "withdraw"))
    
    (ok amount)
  )
)

;; Create bonus campaign
(define-public (create-bonus-campaign 
    (campaign-id uint)
    (name (string-ascii 50))
    (bonus-percentage uint)
    (duration-blocks uint)
    (budget uint)
    (task-type-filter (optional uint))
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (<= bonus-percentage u100) ERR-INVALID-INPUT)
    (asserts! (> budget u0) ERR-INVALID-INPUT)
    
    (map-set bonus-campaigns
      { campaign-id: campaign-id }
      {
        name: name,
        bonus-percentage: bonus-percentage,
        start-height: stacks-block-height,
        end-height: (+ stacks-block-height duration-blocks),
        task-type-filter: task-type-filter,
        active: true,
        total-budget: budget,
        spent-amount: u0
      }
    )
    
    (ok campaign-id)
  )
)

;; Update contract settings
(define-public (update-reward-settings 
    (new-validator-percentage uint)
    (new-quality-bonus-percentage uint)
    (new-minimum-withdrawal uint)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (<= new-validator-percentage u30) ERR-INVALID-INPUT)
    (asserts! (<= new-quality-bonus-percentage u50) ERR-INVALID-INPUT)
    
    (var-set validator-reward-percentage new-validator-percentage)
    (var-set quality-bonus-percentage new-quality-bonus-percentage)
    (var-set minimum-withdrawal-amount new-minimum-withdrawal)
    
    (ok true)
  )
)

;; Read-only Functions

;; Get reward claim details
(define-read-only (get-reward-claim (task-id uint) (labeler principal))
  (map-get? reward-claims { task-id: task-id, labeler: labeler })
)

;; Get validator payment details
(define-read-only (get-validator-payment (task-id uint) (validator principal))
  (map-get? validator-payments { task-id: task-id, validator: validator })
)

;; Get user balance
(define-read-only (get-user-balance (user principal))
  (default-to
    { available-balance: u0, total-earned: u0, total-withdrawn: u0, 
      pending-rewards: u0, locked-funds: u0, last-activity: u0 }
    (map-get? user-balances { user: user })
  )
)

;; Get user tier information
(define-read-only (get-user-tier-info (user principal))
  (default-to
    { current-tier: TIER-BRONZE, tier-points: u0, next-tier-requirement: u1000,
      tier-upgrade-height: u0, tier-benefits-active: true }
    (map-get? user-tier-info { user: user })
  )
)

;; Get escrow account details
(define-read-only (get-escrow-account (task-id uint))
  (map-get? escrow-accounts { task-id: task-id })
)

;; Get bonus campaign details
(define-read-only (get-bonus-campaign (campaign-id uint))
  (map-get? bonus-campaigns { campaign-id: campaign-id })
)

;; Get reward history
(define-read-only (get-reward-history (user principal) (reward-index uint))
  (map-get? reward-history { user: user, reward-index: reward-index })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-rewards-distributed: (var-get total-rewards-distributed),
    reward-pool-balance: (var-get reward-pool-balance),
    platform-reserve: (var-get platform-reserve),
    active-campaigns: u0 ;; Simplified
  }
)

;; Private Functions

;; Get tier multiplier based on user tier
(define-private (get-tier-multiplier (tier uint))
  (if (is-eq tier TIER-PLATINUM)
    PLATINUM-MULTIPLIER
    (if (is-eq tier TIER-GOLD)
      GOLD-MULTIPLIER
      (if (is-eq tier TIER-SILVER)
        SILVER-MULTIPLIER
        BRONZE-MULTIPLIER
      )
    )
  )
)

;; Calculate quality bonus based on score
(define-private (calculate-quality-bonus (base-reward uint) (quality-score uint))
  (if (>= quality-score EXCELLENT-THRESHOLD)
    (/ (* base-reward (var-get quality-bonus-percentage)) u100)
    (if (>= quality-score GOOD-THRESHOLD)
      (/ (* base-reward (/ (var-get quality-bonus-percentage) u2)) u100)
      u0
    )
  )
)

;; Calculate reputation bonus
(define-private (calculate-reputation-bonus (base-reward uint) (tier uint))
  (let (
    (multiplier (get-tier-multiplier tier))
  )
    (- (/ (* base-reward multiplier) u100) base-reward)
  )
)

;; Update user balance
(define-private (update-user-balance (user principal) (amount uint) (operation (string-ascii 10)))
  (let (
    (current-balance (get-user-balance user))
  )
    (if (is-eq operation "earn")
      (map-set user-balances
        { user: user }
        (merge current-balance {
          available-balance: (+ (get available-balance current-balance) amount),
          total-earned: (+ (get total-earned current-balance) amount),
          last-activity: stacks-block-height
        })
      )
      (map-set user-balances
        { user: user }
        (merge current-balance {
          available-balance: (- (get available-balance current-balance) amount),
          total-withdrawn: (+ (get total-withdrawn current-balance) amount),
          last-activity: stacks-block-height
        })
      )
    )
    (ok true)
  )
)

;; Update tier progress
(define-private (update-tier-progress (user principal) (reward-amount uint) (quality-score uint))
  (let (
    (current-tier-info (get-user-tier-info user))
    (tier-points-earned (+ (/ reward-amount u100) (/ quality-score u10)))
    (new-tier-points (+ (get tier-points current-tier-info) tier-points-earned))
  )
    (let (
      (new-tier (calculate-user-tier new-tier-points))
    )
      (map-set user-tier-info
        { user: user }
        (merge current-tier-info {
          tier-points: new-tier-points,
          current-tier: new-tier,
          tier-upgrade-height: (if (> new-tier (get current-tier current-tier-info))
                                 stacks-block-height
                                 (get tier-upgrade-height current-tier-info))
        })
      )
    )
    (ok true)
  )
)

;; Calculate user tier based on points
(define-private (calculate-user-tier (tier-points uint))
  (if (>= tier-points u10000)
    TIER-PLATINUM
    (if (>= tier-points u5000)
      TIER-GOLD
      (if (>= tier-points u1000)
        TIER-SILVER
        TIER-BRONZE
      )
    )
  )
)

;; Record reward transaction in history
(define-private (record-reward-history (user principal) (task-id uint) (amount uint) (reward-type (string-ascii 20)) (quality-score uint))
  ;; Simplified history recording - in real implementation would manage indexes
  (ok true)
)
