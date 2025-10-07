;; Task Registry Contract
;; Smart contract to publish and manage data labeling tasks
;; Handles task creation, assignment, submission tracking, and quality validation

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u300))
(define-constant ERR-NOT-FOUND (err u301))
(define-constant ERR-INVALID-INPUT (err u302))
(define-constant ERR-INSUFFICIENT-BALANCE (err u303))
(define-constant ERR-UNAUTHORIZED (err u304))
(define-constant ERR-TASK-EXPIRED (err u305))
(define-constant ERR-TASK-FULL (err u306))
(define-constant ERR-ALREADY-ASSIGNED (err u307))
(define-constant ERR-ALREADY-SUBMITTED (err u308))
(define-constant ERR-INVALID-QUALITY (err u309))

;; Task status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-ASSIGNED u2)
(define-constant STATUS-SUBMITTED u3)
(define-constant STATUS-VALIDATED u4)
(define-constant STATUS-COMPLETED u5)
(define-constant STATUS-EXPIRED u6)

;; Task type constants
(define-constant TYPE-IMAGE-CLASSIFICATION u1)
(define-constant TYPE-TEXT-ANNOTATION u2)
(define-constant TYPE-AUDIO-LABELING u3)
(define-constant TYPE-DATA-VERIFICATION u4)
(define-constant TYPE-CUSTOM u5)

;; Quality thresholds
(define-constant MIN-QUALITY-SCORE u70)
(define-constant MAX-VALIDATORS-PER-TASK u5)
(define-constant DEFAULT-TASK-DURATION u1440) ;; 24 hours in blocks

;; Data Variables
(define-data-var next-task-id uint u1)
(define-data-var minimum-task-reward uint u1000) ;; Minimum reward in microSTX
(define-data-var validator-fee-percentage uint u10) ;; 10% validator fee
(define-data-var platform-fee-percentage uint u5) ;; 5% platform fee
(define-data-var reputation-threshold uint u50) ;; Minimum reputation to create tasks

;; Data Maps
(define-map tasks
  { task-id: uint }
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    task-type: uint,
    reward-amount: uint,
    max-participants: uint,
    current-participants: uint,
    quality-threshold: uint,
    deadline: uint,
    status: uint,
    creation-height: uint,
    data-url: (string-ascii 200),
    requirements: (string-ascii 300)
  }
)

(define-map task-assignments
  { task-id: uint, labeler: principal }
  {
    assigned-height: uint,
    submission-height: (optional uint),
    labels-url: (optional (string-ascii 200)),
    quality-score: uint,
    validated: bool,
    validator-count: uint,
    reward-claimed: bool
  }
)

(define-map task-validations
  { task-id: uint, labeler: principal, validator: principal }
  {
    quality-score: uint,
    validation-height: uint,
    comments: (string-ascii 200),
    approved: bool
  }
)

(define-map user-profiles
  { user: principal }
  {
    reputation-score: uint,
    tasks-completed: uint,
    tasks-created: uint,
    total-earned: uint,
    average-quality: uint,
    specialties: (list 3 uint),
    active-since: uint
  }
)

(define-map task-categories
  { category-id: uint }
  {
    name: (string-ascii 50),
    description: (string-ascii 200),
    active: bool,
    task-count: uint
  }
)

(define-map labeler-qualifications
  { labeler: principal, task-type: uint }
  {
    qualified: bool,
    certification-level: uint,
    experience-points: uint,
    last-updated: uint
  }
)

;; Public Functions

;; Create a new labeling task
(define-public (create-task 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (task-type uint)
    (reward-amount uint)
    (max-participants uint)
    (quality-threshold uint)
    (duration-blocks uint)
    (data-url (string-ascii 200))
    (requirements (string-ascii 300))
  )
  (let (
    (task-id (var-get next-task-id))
    (total-cost (* reward-amount max-participants))
    (platform-fee (/ (* total-cost (var-get platform-fee-percentage)) u100))
    (total-required (+ total-cost platform-fee))
    (creator-profile (get-user-profile tx-sender))
  )
    ;; Validations
    (asserts! (>= reward-amount (var-get minimum-task-reward)) ERR-INVALID-INPUT)
    (asserts! (and (>= task-type TYPE-IMAGE-CLASSIFICATION) (<= task-type TYPE-CUSTOM)) ERR-INVALID-INPUT)
    (asserts! (and (>= quality-threshold MIN-QUALITY-SCORE) (<= quality-threshold u100)) ERR-INVALID-INPUT)
    (asserts! (and (> max-participants u0) (<= max-participants u50)) ERR-INVALID-INPUT)
    (asserts! (> duration-blocks u0) ERR-INVALID-INPUT)
    (asserts! (>= (stx-get-balance tx-sender) total-required) ERR-INSUFFICIENT-BALANCE)
    
    ;; Check creator reputation
    (asserts! (>= (get reputation-score creator-profile) (var-get reputation-threshold)) ERR-UNAUTHORIZED)
    
    ;; Transfer total cost to contract
    (try! (stx-transfer? total-required tx-sender (as-contract tx-sender)))
    
    ;; Create task
    (map-set tasks
      { task-id: task-id }
      {
        creator: tx-sender,
        title: title,
        description: description,
        task-type: task-type,
        reward-amount: reward-amount,
        max-participants: max-participants,
        current-participants: u0,
        quality-threshold: quality-threshold,
        deadline: (+ stacks-block-height duration-blocks),
        status: STATUS-ACTIVE,
        creation-height: stacks-block-height,
        data-url: data-url,
        requirements: requirements
      }
    )
    
    ;; Update creator profile
    (unwrap-panic (update-user-profile tx-sender "create" u0))
    
    ;; Update task counter
    (var-set next-task-id (+ task-id u1))
    
    (ok task-id)
  )
)

;; Assign labeler to a task
(define-public (assign-task (task-id uint))
  (let (
    (task-info (unwrap! (map-get? tasks { task-id: task-id }) ERR-NOT-FOUND))
    (current-height stacks-block-height)
  )
    ;; Validations
    (asserts! (is-eq (get status task-info) STATUS-ACTIVE) ERR-INVALID-INPUT)
    (asserts! (< current-height (get deadline task-info)) ERR-TASK-EXPIRED)
    (asserts! (< (get current-participants task-info) (get max-participants task-info)) ERR-TASK-FULL)
    (asserts! (is-none (map-get? task-assignments { task-id: task-id, labeler: tx-sender })) ERR-ALREADY-ASSIGNED)
    
    ;; Check qualifications
    (try! (check-labeler-qualifications tx-sender (get task-type task-info)))
    
    ;; Create assignment
    (map-set task-assignments
      { task-id: task-id, labeler: tx-sender }
      {
        assigned-height: current-height,
        submission-height: none,
        labels-url: none,
        quality-score: u0,
        validated: false,
        validator-count: u0,
        reward-claimed: false
      }
    )
    
    ;; Update task participants count
    (map-set tasks
      { task-id: task-id }
      (merge task-info {
        current-participants: (+ (get current-participants task-info) u1),
        status: (if (is-eq (+ (get current-participants task-info) u1) (get max-participants task-info))
                   STATUS-ASSIGNED
                   STATUS-ACTIVE)
      })
    )
    
    (ok true)
  )
)

;; Submit completed labels for a task
(define-public (submit-labels (task-id uint) (labels-url (string-ascii 200)))
  (let (
    (task-info (unwrap! (map-get? tasks { task-id: task-id }) ERR-NOT-FOUND))
    (assignment (unwrap! (map-get? task-assignments { task-id: task-id, labeler: tx-sender }) ERR-NOT-FOUND))
    (current-height stacks-block-height)
  )
    ;; Validations
    (asserts! (< current-height (get deadline task-info)) ERR-TASK-EXPIRED)
    (asserts! (is-none (get submission-height assignment)) ERR-ALREADY-SUBMITTED)
    
    ;; Update assignment with submission
    (map-set task-assignments
      { task-id: task-id, labeler: tx-sender }
      (merge assignment {
        submission-height: (some current-height),
        labels-url: (some labels-url)
      })
    )
    
    ;; Update task status if all participants submitted
    (unwrap-panic (check-task-completion task-id))
    
    (ok true)
  )
)

;; Validate submitted labels
(define-public (validate-submission 
    (task-id uint)
    (labeler principal)
    (quality-score uint)
    (approved bool)
    (comments (string-ascii 200))
  )
  (let (
    (task-info (unwrap! (map-get? tasks { task-id: task-id }) ERR-NOT-FOUND))
    (assignment (unwrap! (map-get? task-assignments { task-id: task-id, labeler: labeler }) ERR-NOT-FOUND))
    (validator-profile (get-user-profile tx-sender))
  )
    ;; Validations
    (asserts! (not (is-eq tx-sender labeler)) ERR-UNAUTHORIZED)
    (asserts! (>= (get reputation-score validator-profile) (var-get reputation-threshold)) ERR-UNAUTHORIZED)
    (asserts! (and (>= quality-score u0) (<= quality-score u100)) ERR-INVALID-INPUT)
    (asserts! (is-some (get submission-height assignment)) ERR-NOT-FOUND)
    (asserts! (is-none (map-get? task-validations { task-id: task-id, labeler: labeler, validator: tx-sender })) ERR-ALREADY-SUBMITTED)
    
    ;; Create validation record
    (map-set task-validations
      { task-id: task-id, labeler: labeler, validator: tx-sender }
      {
        quality-score: quality-score,
        validation-height: stacks-block-height,
        comments: comments,
        approved: approved
      }
    )
    
    ;; Update assignment validation count
    (let (
      (new-validator-count (+ (get validator-count assignment) u1))
      (current-quality (get quality-score assignment))
      (updated-quality (/ (+ (* current-quality (get validator-count assignment)) quality-score) new-validator-count))
    )
      (map-set task-assignments
        { task-id: task-id, labeler: labeler }
        (merge assignment {
          validator-count: new-validator-count,
          quality-score: updated-quality,
          validated: (>= updated-quality (get quality-threshold task-info))
        })
      )
    )
    
    ;; Update validator profile
    (unwrap-panic (update-user-profile tx-sender "validate" quality-score))
    
    (ok true)
  )
)

;; Update task category
(define-public (update-task-category 
    (category-id uint)
    (name (string-ascii 50))
    (description (string-ascii 200))
    (active bool)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    
    (map-set task-categories
      { category-id: category-id }
      {
        name: name,
        description: description,
        active: active,
        task-count: u0
      }
    )
    
    (ok true)
  )
)

;; Update labeler qualifications
(define-public (update-qualifications 
    (labeler principal)
    (task-type uint)
    (qualified bool)
    (certification-level uint)
    (experience-points uint)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    
    (map-set labeler-qualifications
      { labeler: labeler, task-type: task-type }
      {
        qualified: qualified,
        certification-level: certification-level,
        experience-points: experience-points,
        last-updated: stacks-block-height
      }
    )
    
    (ok true)
  )
)

;; Update contract settings
(define-public (update-settings 
    (new-minimum-reward uint)
    (new-validator-fee uint)
    (new-platform-fee uint)
    (new-reputation-threshold uint)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (<= new-validator-fee u20) ERR-INVALID-INPUT)
    (asserts! (<= new-platform-fee u20) ERR-INVALID-INPUT)
    
    (var-set minimum-task-reward new-minimum-reward)
    (var-set validator-fee-percentage new-validator-fee)
    (var-set platform-fee-percentage new-platform-fee)
    (var-set reputation-threshold new-reputation-threshold)
    
    (ok true)
  )
)

;; Read-only Functions

;; Get task details
(define-read-only (get-task (task-id uint))
  (map-get? tasks { task-id: task-id })
)

;; Get task assignment details
(define-read-only (get-assignment (task-id uint) (labeler principal))
  (map-get? task-assignments { task-id: task-id, labeler: labeler })
)

;; Get validation details
(define-read-only (get-validation (task-id uint) (labeler principal) (validator principal))
  (map-get? task-validations { task-id: task-id, labeler: labeler, validator: validator })
)

;; Get user profile
(define-read-only (get-user-profile (user principal))
  (default-to
    { reputation-score: u50, tasks-completed: u0, tasks-created: u0, total-earned: u0, 
      average-quality: u0, specialties: (list), active-since: stacks-block-height }
    (map-get? user-profiles { user: user })
  )
)

;; Get task category
(define-read-only (get-task-category (category-id uint))
  (map-get? task-categories { category-id: category-id })
)

;; Get labeler qualifications
(define-read-only (get-qualifications (labeler principal) (task-type uint))
  (map-get? labeler-qualifications { labeler: labeler, task-type: task-type })
)

;; Get active tasks count
(define-read-only (get-active-tasks-count)
  ;; Simplified - in real implementation would iterate through tasks
  (var-get next-task-id)
)

;; Get contract settings
(define-read-only (get-contract-settings)
  {
    minimum-task-reward: (var-get minimum-task-reward),
    validator-fee-percentage: (var-get validator-fee-percentage),
    platform-fee-percentage: (var-get platform-fee-percentage),
    reputation-threshold: (var-get reputation-threshold)
  }
)

;; Private Functions

;; Check if labeler is qualified for task type
(define-private (check-labeler-qualifications (labeler principal) (task-type uint))
  (let (
    (qualifications (map-get? labeler-qualifications { labeler: labeler, task-type: task-type }))
  )
    (if (is-some qualifications)
      (if (get qualified (unwrap-panic qualifications))
        (ok true)
        ERR-UNAUTHORIZED)
      (ok true) ;; Allow if no specific qualifications required
    )
  )
)

;; Update user profile based on activity
(define-private (update-user-profile (user principal) (activity (string-ascii 10)) (score uint))
  (let (
    (current-profile (get-user-profile user))
  )
    (if (is-eq activity "create")
      (map-set user-profiles
        { user: user }
        (merge current-profile { 
          tasks-created: (+ (get tasks-created current-profile) u1),
          reputation-score: (if (< (get reputation-score current-profile) u100)
                             (+ (get reputation-score current-profile) u1)
                             u100)
        })
      )
      (if (is-eq activity "complete")
        (map-set user-profiles
          { user: user }
          (merge current-profile {
            tasks-completed: (+ (get tasks-completed current-profile) u1),
            total-earned: (+ (get total-earned current-profile) score),
            reputation-score: (if (< (get reputation-score current-profile) u100)
                               (+ (get reputation-score current-profile) u2)
                               u100)
          })
        )
        (map-set user-profiles
          { user: user }
          (merge current-profile {
            reputation-score: (if (< (get reputation-score current-profile) u100)
                               (+ (get reputation-score current-profile) u1)
                               u100)
          })
        )
      )
    )
    (ok true)
  )
)

;; Check if all participants have submitted and update task status
(define-private (check-task-completion (task-id uint))
  ;; Simplified completion check - in real implementation would verify all submissions
  (ok true)
)
