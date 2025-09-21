;; TeleCare Provider Contract
;; Manages healthcare provider registration and consultation services
;; Handles provider verification and consultation capacity management

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-unauthorized (err u203))
(define-constant err-insufficient-payment (err u204))
(define-constant err-provider-inactive (err u205))
(define-constant err-no-availability (err u206))
(define-constant err-invalid-rating (err u207))

;; Provider registration fee in microSTX
(define-constant registration-fee u5000000) ;; 5 STX

;; Maximum rating value
(define-constant max-rating u5)

;; Data Variables
(define-data-var next-provider-id uint u1)
(define-data-var next-consultation-id uint u1)
(define-data-var total-providers uint u0)
(define-data-var total-consultations uint u0)
(define-data-var contract-balance uint u0)
(define-data-var registration-enabled bool true)

;; Data Maps
(define-map providers
  { provider-id: uint }
  {
    address: principal,
    name: (string-ascii 100),
    specialty: (string-ascii 50),
    license-number: (string-ascii 50),
    verified: bool,
    active: bool,
    registration-block: uint,
    total-consultations: uint,
    rating: uint,
    rating-count: uint
  }
)

(define-map provider-addresses
  { address: principal }
  { provider-id: uint }
)

(define-map provider-availability
  { provider-id: uint }
  {
    max-daily-consultations: uint,
    current-daily-consultations: uint,
    consultation-fee: uint,
    available: bool,
    last-reset-block: uint
  }
)

(define-map consultations
  { consultation-id: uint }
  {
    provider-id: uint,
    patient: principal,
    consultation-block: uint,
    fee: uint,
    status: uint, ;; 1=scheduled, 2=completed, 3=cancelled
    rating: uint,
    notes-hash: (optional (buff 32))
  }
)

(define-map patient-consultations
  { patient: principal, index: uint }
  { consultation-id: uint }
)

(define-map patient-consultation-count
  { patient: principal }
  { count: uint }
)

(define-map provider-consultations
  { provider-id: uint, index: uint }
  { consultation-id: uint }
)

(define-map provider-consultation-count
  { provider-id: uint }
  { count: uint }
)

;; Public Functions

;; Register as healthcare provider
(define-public (register-provider 
  (name (string-ascii 100)) 
  (specialty (string-ascii 50)) 
  (license-number (string-ascii 50))
  (payment uint)
)
  (let (
    (provider-id (var-get next-provider-id))
    (current-block stacks-block-height)
  )
    (asserts! (var-get registration-enabled) (err u208))
    (asserts! (>= payment registration-fee) err-insufficient-payment)
    (asserts! (is-none (map-get? provider-addresses { address: tx-sender })) err-already-exists)
    (asserts! (> (len name) u0) (err u209))
    (asserts! (> (len specialty) u0) (err u210))
    (asserts! (> (len license-number) u0) (err u211))
    
    ;; Transfer registration fee
    (try! (stx-transfer? payment tx-sender contract-owner))
    
    ;; Create provider record
    (map-set providers
      { provider-id: provider-id }
      {
        address: tx-sender,
        name: name,
        specialty: specialty,
        license-number: license-number,
        verified: false,
        active: true,
        registration-block: current-block,
        total-consultations: u0,
        rating: u0,
        rating-count: u0
      }
    )
    
    ;; Link address to provider
    (map-set provider-addresses
      { address: tx-sender }
      { provider-id: provider-id }
    )
    
    ;; Set default availability
    (map-set provider-availability
      { provider-id: provider-id }
      {
        max-daily-consultations: u5,
        current-daily-consultations: u0,
        consultation-fee: u500000, ;; 0.5 STX default
        available: true,
        last-reset-block: current-block
      }
    )
    
    ;; Update counters
    (var-set next-provider-id (+ provider-id u1))
    (var-set total-providers (+ (var-get total-providers) u1))
    (var-set contract-balance (+ (var-get contract-balance) payment))
    
    (ok provider-id)
  )
)

;; Update provider availability settings
(define-public (update-availability 
  (max-daily-consultations uint)
  (consultation-fee uint)
  (available bool)
)
  (let (
    (provider-info (unwrap! (map-get? provider-addresses { address: tx-sender }) err-not-found))
    (provider-id (get provider-id provider-info))
    (current-availability (unwrap! (map-get? provider-availability { provider-id: provider-id }) err-not-found))
  )
    (asserts! (> max-daily-consultations u0) (err u212))
    (asserts! (> consultation-fee u0) (err u213))
    
    ;; Update availability
    (map-set provider-availability
      { provider-id: provider-id }
      (merge current-availability {
        max-daily-consultations: max-daily-consultations,
        consultation-fee: consultation-fee,
        available: available
      })
    )
    
    (ok true)
  )
)

;; Schedule consultation
(define-public (schedule-consultation (provider-id uint) (payment uint))
  (let (
    (consultation-id (var-get next-consultation-id))
    (provider (unwrap! (map-get? providers { provider-id: provider-id }) err-not-found))
    (availability (unwrap! (map-get? provider-availability { provider-id: provider-id }) err-not-found))
    (required-fee (get consultation-fee availability))
    (current-block stacks-block-height)
    (patient-count (default-to u0 (get count (map-get? patient-consultation-count { patient: tx-sender }))))
    (provider-count (default-to u0 (get count (map-get? provider-consultation-count { provider-id: provider-id }))))
  )
    (asserts! (get active provider) err-provider-inactive)
    (asserts! (get verified provider) (err u214))
    (asserts! (get available availability) err-no-availability)
    (asserts! (>= payment required-fee) err-insufficient-payment)
    
    ;; Check and reset daily consultation count if needed
    (let ((updated-availability (reset-daily-count-if-needed provider-id availability current-block)))
      (asserts! (< (get current-daily-consultations updated-availability) 
                   (get max-daily-consultations updated-availability)) err-no-availability)
      
      ;; Transfer consultation fee
      (try! (stx-transfer? payment tx-sender (get address provider)))
      
      ;; Create consultation record
      (map-set consultations
        { consultation-id: consultation-id }
        {
          provider-id: provider-id,
          patient: tx-sender,
          consultation-block: current-block,
          fee: payment,
          status: u1, ;; scheduled
          rating: u0,
          notes-hash: none
        }
      )
      
      ;; Update patient consultation history
      (map-set patient-consultations
        { patient: tx-sender, index: patient-count }
        { consultation-id: consultation-id }
      )
      (map-set patient-consultation-count
        { patient: tx-sender }
        { count: (+ patient-count u1) }
      )
      
      ;; Update provider consultation history
      (map-set provider-consultations
        { provider-id: provider-id, index: provider-count }
        { consultation-id: consultation-id }
      )
      (map-set provider-consultation-count
        { provider-id: provider-id }
        { count: (+ provider-count u1) }
      )
      
      ;; Update availability count
      (map-set provider-availability
        { provider-id: provider-id }
        (merge updated-availability {
          current-daily-consultations: (+ (get current-daily-consultations updated-availability) u1)
        })
      )
      
      ;; Update counters
      (var-set next-consultation-id (+ consultation-id u1))
      (var-set total-consultations (+ (var-get total-consultations) u1))
      
      (ok consultation-id)
    )
  )
)

;; Complete consultation (provider only)
(define-public (complete-consultation (consultation-id uint) (notes-hash (optional (buff 32))))
  (let (
    (consultation (unwrap! (map-get? consultations { consultation-id: consultation-id }) err-not-found))
    (provider-info (unwrap! (map-get? provider-addresses { address: tx-sender }) err-not-found))
    (provider-id (get provider-id provider-info))
    (provider (unwrap! (map-get? providers { provider-id: provider-id }) err-not-found))
  )
    (asserts! (is-eq (get provider-id consultation) provider-id) err-unauthorized)
    (asserts! (is-eq (get status consultation) u1) (err u215)) ;; must be scheduled
    
    ;; Update consultation status
    (map-set consultations
      { consultation-id: consultation-id }
      (merge consultation {
        status: u2, ;; completed
        notes-hash: notes-hash
      })
    )
    
    ;; Update provider stats
    (map-set providers
      { provider-id: provider-id }
      (merge provider {
        total-consultations: (+ (get total-consultations provider) u1)
      })
    )
    
    (ok true)
  )
)

;; Rate provider (patient only)
(define-public (rate-provider (consultation-id uint) (rating uint))
  (let (
    (consultation (unwrap! (map-get? consultations { consultation-id: consultation-id }) err-not-found))
    (provider-id (get provider-id consultation))
    (provider (unwrap! (map-get? providers { provider-id: provider-id }) err-not-found))
    (current-rating (get rating provider))
    (rating-count (get rating-count provider))
  )
    (asserts! (is-eq (get patient consultation) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status consultation) u2) (err u216)) ;; must be completed
    (asserts! (<= rating max-rating) err-invalid-rating)
    (asserts! (> rating u0) err-invalid-rating)
    (asserts! (is-eq (get rating consultation) u0) (err u217)) ;; not already rated
    
    ;; Update consultation with rating
    (map-set consultations
      { consultation-id: consultation-id }
      (merge consultation { rating: rating })
    )
    
    ;; Calculate new average rating
    (let (
      (total-rating-points (+ (* current-rating rating-count) rating))
      (new-rating-count (+ rating-count u1))
      (new-average-rating (/ total-rating-points new-rating-count))
    )
      ;; Update provider rating
      (map-set providers
        { provider-id: provider-id }
        (merge provider {
          rating: new-average-rating,
          rating-count: new-rating-count
        })
      )
    )
    
    (ok true)
  )
)

;; Verify provider (owner only)
(define-public (verify-provider (provider-id uint))
  (let (
    (provider (unwrap! (map-get? providers { provider-id: provider-id }) err-not-found))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set providers
      { provider-id: provider-id }
      (merge provider { verified: true })
    )
    
    (ok true)
  )
)

;; Toggle registration (owner only)
(define-public (toggle-registration)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set registration-enabled (not (var-get registration-enabled)))
    (ok (var-get registration-enabled))
  )
)

;; Read-Only Functions

;; Get provider by ID
(define-read-only (get-provider (provider-id uint))
  (map-get? providers { provider-id: provider-id })
)

;; Get provider by address
(define-read-only (get-provider-by-address (address principal))
  (match (map-get? provider-addresses { address: address })
    provider-info
    (map-get? providers { provider-id: (get provider-id provider-info) })
    none
  )
)

;; Get provider availability
(define-read-only (get-provider-availability (provider-id uint))
  (map-get? provider-availability { provider-id: provider-id })
)

;; Get consultation details
(define-read-only (get-consultation (consultation-id uint))
  (map-get? consultations { consultation-id: consultation-id })
)

;; Get patient consultation history
(define-read-only (get-patient-consultation (patient principal) (index uint))
  (map-get? patient-consultations { patient: patient, index: index })
)

;; Get provider consultation history
(define-read-only (get-provider-consultation (provider-id uint) (index uint))
  (map-get? provider-consultations { provider-id: provider-id, index: index })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-providers: (var-get total-providers),
    total-consultations: (var-get total-consultations),
    contract-balance: (var-get contract-balance),
    registration-enabled: (var-get registration-enabled)
  }
)

;; Private Functions

;; Reset daily consultation count if needed
(define-private (reset-daily-count-if-needed (provider-id uint) (availability {max-daily-consultations: uint, current-daily-consultations: uint, consultation-fee: uint, available: bool, last-reset-block: uint}) (current-block uint))
  (let (
    (blocks-per-day u144) ;; Approximately 144 blocks per day
    (last-reset (get last-reset-block availability))
  )
    (if (>= (- current-block last-reset) blocks-per-day)
      (begin
        (map-set provider-availability
          { provider-id: provider-id }
          (merge availability {
            current-daily-consultations: u0,
            last-reset-block: current-block
          })
        )
        (merge availability {
          current-daily-consultations: u0,
          last-reset-block: current-block
        })
      )
      availability
    )
  )
)
