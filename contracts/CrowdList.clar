;; CrowdList - Crowdfunding platform for music projects
;; Allows fans to invest in albums/tours and earn returns based on performance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-project-not-active (err u104))
(define-constant err-funding-goal-reached (err u105))
(define-constant err-unauthorized (err u106))
(define-constant err-invalid-amount (err u107))
(define-constant err-invalid-input (err u108))

;; Data Variables
(define-data-var next-project-id uint u1)

;; Data Maps
(define-map projects
  { project-id: uint }
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    funding-goal: uint,
    current-funding: uint,
    deadline: uint,
    is-active: bool,
    is-funded: bool,
    total-returns: uint
  }
)

(define-map investments
  { project-id: uint, investor: principal }
  { amount: uint, returns-claimed: uint }
)

(define-map project-investors
  { project-id: uint }
  { investor-count: uint }
)

(define-map user-investments
  { user: principal }
  { total-invested: uint, active-projects: uint }
)

;; Private helper functions
(define-private (is-valid-string (input (string-ascii 500)))
  (> (len input) u0)
)

(define-private (is-valid-project-id (project-id uint))
  (< project-id (var-get next-project-id))
)

;; Read-only functions
(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

(define-read-only (get-investment (project-id uint) (investor principal))
  (map-get? investments { project-id: project-id, investor: investor })
)

(define-read-only (get-user-stats (user principal))
  (map-get? user-investments { user: user })
)

(define-read-only (get-next-project-id)
  (var-get next-project-id)
)

;; Public functions
(define-public (create-project (title (string-ascii 100)) (description (string-ascii 500)) (funding-goal uint) (deadline uint))
  (let
    (
      (project-id (var-get next-project-id))
    )
    ;; Added input validation to fix clarinet warnings
    (asserts! (is-valid-string title) err-invalid-input)
    (asserts! (is-valid-string description) err-invalid-input)
    (asserts! (> funding-goal u0) err-invalid-amount)
    (asserts! (> deadline block-height) err-invalid-amount)

    (map-set projects
      { project-id: project-id }
      {
        creator: tx-sender,
        title: title,
        description: description,
        funding-goal: funding-goal,
        current-funding: u0,
        deadline: deadline,
        is-active: true,
        is-funded: false,
        total-returns: u0
      }
    )

    (map-set project-investors
      { project-id: project-id }
      { investor-count: u0 }
    )

    (var-set next-project-id (+ project-id u1))
    (ok project-id)
  )
)

(define-public (invest-in-project (project-id uint) (amount uint))
  (let
    (
      (project (unwrap! (get-project project-id) err-not-found))
      (existing-investment (default-to { amount: u0, returns-claimed: u0 } 
        (get-investment project-id tx-sender)))
      (user-stats (default-to { total-invested: u0, active-projects: u0 }
        (get-user-stats tx-sender)))
      (investors-data (default-to { investor-count: u0 }
        (map-get? project-investors { project-id: project-id })))
    )
    ;; Added project-id validation
    (asserts! (is-valid-project-id project-id) err-invalid-input)
    (asserts! (get is-active project) err-project-not-active)
    (asserts! (< block-height (get deadline project)) err-project-not-active)
    (asserts! (< (get current-funding project) (get funding-goal project)) err-funding-goal-reached)
    (asserts! (> amount u0) err-invalid-amount)

    ;; Transfer STX from investor to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

    ;; Update project funding
    (map-set projects
      { project-id: project-id }
      (merge project { current-funding: (+ (get current-funding project) amount) })
    )

    ;; Update investment record
    (map-set investments
      { project-id: project-id, investor: tx-sender }
      { 
        amount: (+ (get amount existing-investment) amount),
        returns-claimed: (get returns-claimed existing-investment)
      }
    )

    ;; Update investor count if new investor
    (if (is-eq (get amount existing-investment) u0)
      (map-set project-investors
        { project-id: project-id }
        { investor-count: (+ (get investor-count investors-data) u1) })
      true
    )

    ;; Update user stats
    (map-set user-investments
      { user: tx-sender }
      {
        total-invested: (+ (get total-invested user-stats) amount),
        active-projects: (if (is-eq (get amount existing-investment) u0)
          (+ (get active-projects user-stats) u1)
          (get active-projects user-stats))
      }
    )

    (ok true)
  )
)

(define-public (distribute-returns (project-id uint) (total-returns uint))
  (let
    (
      (project (unwrap! (get-project project-id) err-not-found))
    )
    ;; Added project-id validation
    (asserts! (is-valid-project-id project-id) err-invalid-input)
    (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
    (asserts! (get is-funded project) err-project-not-active)
    (asserts! (> total-returns u0) err-invalid-amount)

    ;; Update project with total returns
    (map-set projects
      { project-id: project-id }
      (merge project { total-returns: (+ (get total-returns project) total-returns) })
    )

    (ok true)
  )
)

(define-public (claim-returns (project-id uint))
  (let
    (
      (project (unwrap! (get-project project-id) err-not-found))
      (investment (unwrap! (get-investment project-id tx-sender) err-not-found))
      (user-share (/ (* (get amount investment) (get total-returns project)) (get current-funding project)))
      (claimable-returns (- user-share (get returns-claimed investment)))
    )
    ;; Added project-id validation to fix clarinet warnings
    (asserts! (is-valid-project-id project-id) err-invalid-input)
    (asserts! (> claimable-returns u0) err-invalid-amount)

    ;; Transfer returns to investor
    (try! (as-contract (stx-transfer? claimable-returns tx-sender tx-sender)))

    ;; Update claimed returns
    (map-set investments
      { project-id: project-id, investor: tx-sender }
      (merge investment { returns-claimed: user-share })
    )

    (ok claimable-returns)
  )
)

(define-public (mark-project-funded (project-id uint))
  (let
    (
      (project (unwrap! (get-project project-id) err-not-found))
    )
    ;; Added project-id validation
    (asserts! (is-valid-project-id project-id) err-invalid-input)
    (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
    (asserts! (>= (get current-funding project) (get funding-goal project)) err-insufficient-funds)

    (map-set projects
      { project-id: project-id }
      (merge project { is-funded: true })
    )

    (ok true)
  )
)

;; Admin functions
(define-public (emergency-pause-project (project-id uint))
  (let
    (
      (project (unwrap! (get-project project-id) err-not-found))
    )
    ;; Added project-id validation to fix clarinet warnings
    (asserts! (is-valid-project-id project-id) err-invalid-input)
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)

    (map-set projects
      { project-id: project-id }
      (merge project { is-active: false })
    )

    (ok true)
  )
)
