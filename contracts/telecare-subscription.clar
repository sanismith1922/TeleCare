;; TeleCare Subscription Contract
;; Manages patient subscriptions and access passes for telemedicine services
;; Provides secure, blockchain-based subscription tokens for remote healthcare access

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-payment (err u103))
(define-constant err-subscription-expired (err u104))
(define-constant err-invalid-tier (err u105))
(define-constant err-unauthorized (err u106))

;; Subscription tiers
(define-constant tier-basic u1)
(define-constant tier-premium u2)
(define-constant tier-family u3)

;; Pricing in microSTX
(define-constant basic-price u1000000)    ;; 1 STX
(define-constant premium-price u2500000)  ;; 2.5 STX
(define-constant family-price u4000000)   ;; 4 STX

;; Subscription duration in blocks (approximately 30 days)
(define-constant subscription-duration u4320)

;; Data Variables
(define-data-var next-subscription-id uint u1)
(define-data-var contract-balance uint u0)
(define-data-var total-subscriptions uint u0)
(define-data-var emergency-pause bool false)

;; Data Maps
(define-map subscriptions
  { subscription-id: uint }
  {
    patient: principal,
    tier: uint,
    start-block: uint,
    end-block: uint,
    active: bool,
    consultations-used: uint,
    max-consultations: uint
  }
)

(define-map patient-subscriptions
  { patient: principal }
  { subscription-id: uint }
)

(define-map subscription-history
  { patient: principal, index: uint }
  {
    subscription-id: uint,
    tier: uint,
    start-block: uint,
    end-block: uint,
    total-consultations: uint
  }
)

(define-map patient-history-count
  { patient: principal }
  { count: uint }
)

;; Public Functions

;; Create new subscription
(define-public (create-subscription (tier uint) (payment uint))
  (let (
    (subscription-id (var-get next-subscription-id))
    (required-price (get-tier-price tier))
    (max-consultations (get-tier-consultations tier))
    (current-block stacks-block-height)
    (end-block (+ current-block subscription-duration))
  )
    (asserts! (not (var-get emergency-pause)) (err u107))
    (asserts! (is-valid-tier tier) err-invalid-tier)
    (asserts! (>= payment required-price) err-insufficient-payment)
    (asserts! (is-none (map-get? patient-subscriptions { patient: tx-sender })) err-already-exists)
    
    ;; Transfer payment
    (try! (stx-transfer? payment tx-sender contract-owner))
    
    ;; Create subscription
    (map-set subscriptions
      { subscription-id: subscription-id }
      {
        patient: tx-sender,
        tier: tier,
        start-block: current-block,
        end-block: end-block,
        active: true,
        consultations-used: u0,
        max-consultations: max-consultations
      }
    )
    
    ;; Link patient to subscription
    (map-set patient-subscriptions
      { patient: tx-sender }
      { subscription-id: subscription-id }
    )
    
    ;; Update history
    (add-to-history tx-sender subscription-id tier current-block end-block)
    
    ;; Update counters
    (var-set next-subscription-id (+ subscription-id u1))
    (var-set total-subscriptions (+ (var-get total-subscriptions) u1))
    (var-set contract-balance (+ (var-get contract-balance) payment))
    
    (ok subscription-id)
  )
)

;; Renew existing subscription
(define-public (renew-subscription (payment uint))
  (let (
    (patient-sub (unwrap! (map-get? patient-subscriptions { patient: tx-sender }) err-not-found))
    (subscription-id (get subscription-id patient-sub))
    (subscription (unwrap! (map-get? subscriptions { subscription-id: subscription-id }) err-not-found))
    (tier (get tier subscription))
    (required-price (get-tier-price tier))
    (max-consultations (get-tier-consultations tier))
    (current-block stacks-block-height)
    (new-end-block (+ current-block subscription-duration))
  )
    (asserts! (not (var-get emergency-pause)) (err u107))
    (asserts! (>= payment required-price) err-insufficient-payment)
    
    ;; Transfer payment
    (try! (stx-transfer? payment tx-sender contract-owner))
    
    ;; Update subscription
    (map-set subscriptions
      { subscription-id: subscription-id }
      (merge subscription {
        start-block: current-block,
        end-block: new-end-block,
        active: true,
        consultations-used: u0
      })
    )
    
    ;; Update history
    (add-to-history tx-sender subscription-id tier current-block new-end-block)
    
    ;; Update balance
    (var-set contract-balance (+ (var-get contract-balance) payment))
    
    (ok subscription-id)
  )
)

;; Use consultation (called by provider contract)
(define-public (use-consultation (patient principal))
  (let (
    (patient-sub (unwrap! (map-get? patient-subscriptions { patient: patient }) err-not-found))
    (subscription-id (get subscription-id patient-sub))
    (subscription (unwrap! (map-get? subscriptions { subscription-id: subscription-id }) err-not-found))
    (consultations-used (get consultations-used subscription))
    (max-consultations (get max-consultations subscription))
  )
    (asserts! (not (var-get emergency-pause)) (err u107))
    (asserts! (is-subscription-active patient) err-subscription-expired)
    (asserts! (< consultations-used max-consultations) (err u108))
    
    ;; Update consultation count
    (map-set subscriptions
      { subscription-id: subscription-id }
      (merge subscription { consultations-used: (+ consultations-used u1) })
    )
    
    (ok (+ consultations-used u1))
  )
)

;; Cancel subscription
(define-public (cancel-subscription)
  (let (
    (patient-sub (unwrap! (map-get? patient-subscriptions { patient: tx-sender }) err-not-found))
    (subscription-id (get subscription-id patient-sub))
    (subscription (unwrap! (map-get? subscriptions { subscription-id: subscription-id }) err-not-found))
  )
    (asserts! (not (var-get emergency-pause)) (err u107))
    (asserts! (get active subscription) err-not-found)
    
    ;; Deactivate subscription
    (map-set subscriptions
      { subscription-id: subscription-id }
      (merge subscription { active: false })
    )
    
    (ok true)
  )
)

;; Emergency pause (owner only)
(define-public (toggle-emergency-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-pause (not (var-get emergency-pause)))
    (ok (var-get emergency-pause))
  )
)

;; Read-Only Functions

;; Check if subscription is active
(define-read-only (is-subscription-active (patient principal))
  (match (map-get? patient-subscriptions { patient: patient })
    patient-sub
    (match (map-get? subscriptions { subscription-id: (get subscription-id patient-sub) })
      subscription
      (and
        (get active subscription)
        (>= (get end-block subscription) stacks-block-height)
      )
      false
    )
    false
  )
)

;; Get subscription details
(define-read-only (get-subscription (patient principal))
  (match (map-get? patient-subscriptions { patient: patient })
    patient-sub
    (map-get? subscriptions { subscription-id: (get subscription-id patient-sub) })
    none
  )
)

;; Get tier price
(define-read-only (get-tier-price (tier uint))
  (if (is-eq tier tier-basic)
    basic-price
    (if (is-eq tier tier-premium)
      premium-price
      (if (is-eq tier tier-family)
        family-price
        u0
      )
    )
  )
)

;; Get tier consultation limit
(define-read-only (get-tier-consultations (tier uint))
  (if (is-eq tier tier-basic)
    u3
    (if (is-eq tier tier-premium)
      u10
      (if (is-eq tier tier-family)
        u20
        u0
      )
    )
  )
)

;; Get remaining consultations
(define-read-only (get-remaining-consultations (patient principal))
  (match (get-subscription patient)
    subscription
    (some (- (get max-consultations subscription) (get consultations-used subscription)))
    none
  )
)

;; Get subscription history
(define-read-only (get-subscription-history (patient principal) (index uint))
  (map-get? subscription-history { patient: patient, index: index })
)

;; Get total subscriptions
(define-read-only (get-total-subscriptions)
  (var-get total-subscriptions)
)

;; Get contract stats
(define-read-only (get-contract-stats)
  {
    total-subscriptions: (var-get total-subscriptions),
    contract-balance: (var-get contract-balance),
    emergency-pause: (var-get emergency-pause)
  }
)

;; Private Functions

;; Validate tier
(define-private (is-valid-tier (tier uint))
  (or (is-eq tier tier-basic)
      (or (is-eq tier tier-premium)
          (is-eq tier tier-family)))
)

;; Add subscription to history
(define-private (add-to-history (patient principal) (subscription-id uint) (tier uint) (start-block uint) (end-block uint))
  (let (
    (current-count (default-to u0 (get count (map-get? patient-history-count { patient: patient }))))
    (new-count (+ current-count u1))
  )
    (map-set subscription-history
      { patient: patient, index: current-count }
      {
        subscription-id: subscription-id,
        tier: tier,
        start-block: start-block,
        end-block: end-block,
        total-consultations: u0
      }
    )
    (map-set patient-history-count
      { patient: patient }
      { count: new-count }
    )
    true
  )
)
