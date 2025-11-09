;; title: weather-based-payout-system
;; version: 1.0.0
;; summary: Parametric crop insurance with weather oracle integration
;; description: Automates insurance payouts based on weather data thresholds

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-POLICY-NOT-FOUND (err u101))
(define-constant ERR-POLICY-EXPIRED (err u102))
(define-constant ERR-POLICY-ALREADY-EXISTS (err u103))
(define-constant ERR-INSUFFICIENT-FUNDS (err u104))
(define-constant ERR-INVALID-PARAMETERS (err u105))
(define-constant ERR-PAYOUT-ALREADY-PROCESSED (err u106))
(define-constant ERR-THRESHOLD-NOT-MET (err u107))
(define-constant ERR-NOT-ORACLE (err u108))

;; Weather event types
(define-constant EVENT-DROUGHT u1)
(define-constant EVENT-FLOOD u2)
(define-constant EVENT-EXTREME-HEAT u3)
(define-constant EVENT-FROST u4)

;; Data Variables
(define-data-var policy-nonce uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-payouts-made uint u0)
(define-data-var oracle-address principal CONTRACT-OWNER)

;; Data Maps

;; Insurance policies
(define-map policies
  { policy-id: uint }
  {
    farmer: principal,
    premium: uint,
    coverage-amount: uint,
    start-block: uint,
    end-block: uint,
    location-lat: int,
    location-lon: int,
    crop-type: (string-ascii 20),
    event-type: uint,
    threshold-value: int,
    is-active: bool,
    payout-processed: bool
  }
)

;; Weather data records from oracle
(define-map weather-records
  { policy-id: uint, block-height: uint }
  {
    temperature: int,
    rainfall: uint,
    humidity: uint,
    timestamp: uint,
    oracle: principal
  }
)

;; Farmer policy index
(define-map farmer-policies
  { farmer: principal, index: uint }
  { policy-id: uint }
)

(define-map farmer-policy-count
  { farmer: principal }
  { count: uint }
)

;; Premium calculation factors
(define-map risk-factors
  { location-lat: int, location-lon: int, event-type: uint }
  { risk-multiplier: uint }
)

;; Public Functions

;; Purchase insurance policy
(define-public (purchase-policy
  (coverage-amount uint)
  (duration-blocks uint)
  (location-lat int)
  (location-lon int)
  (crop-type (string-ascii 20))
  (event-type uint)
  (threshold-value int))
  (let
    (
      (policy-id (+ (var-get policy-nonce) u1))
      (premium (calculate-premium coverage-amount duration-blocks event-type))
      (farmer tx-sender)
      (farmer-count (default-to u0 (get count (map-get? farmer-policy-count { farmer: farmer }))))
    )
    ;; Validate parameters
    (asserts! (and (> coverage-amount u0) (> duration-blocks u0)) ERR-INVALID-PARAMETERS)
    (asserts! (or (is-eq event-type EVENT-DROUGHT)
                   (is-eq event-type EVENT-FLOOD)
                   (is-eq event-type EVENT-EXTREME-HEAT)
                   (is-eq event-type EVENT-FROST)) ERR-INVALID-PARAMETERS)
    
    ;; Transfer premium from farmer
    (try! (stx-transfer? premium farmer (as-contract tx-sender)))
    
    ;; Create policy
    (map-set policies
      { policy-id: policy-id }
      {
        farmer: farmer,
        premium: premium,
        coverage-amount: coverage-amount,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        location-lat: location-lat,
        location-lon: location-lon,
        crop-type: crop-type,
        event-type: event-type,
        threshold-value: threshold-value,
        is-active: true,
        payout-processed: false
      }
    )
    
    ;; Update farmer policy index
    (map-set farmer-policies
      { farmer: farmer, index: farmer-count }
      { policy-id: policy-id }
    )
    (map-set farmer-policy-count
      { farmer: farmer }
      { count: (+ farmer-count u1) }
    )
    
    ;; Update statistics
    (var-set policy-nonce policy-id)
    (var-set total-premiums-collected (+ (var-get total-premiums-collected) premium))
    
    (ok policy-id)
  )
)

;; Oracle submits weather data
(define-public (submit-weather-data
  (policy-id uint)
  (temperature int)
  (rainfall uint)
  (humidity uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) ERR-POLICY-NOT-FOUND))
    )
    ;; Verify caller is authorized oracle
    (asserts! (is-eq tx-sender (var-get oracle-address)) ERR-NOT-ORACLE)
    
    ;; Verify policy is active
    (asserts! (get is-active policy) ERR-POLICY-EXPIRED)
    (asserts! (<= stacks-block-height (get end-block policy)) ERR-POLICY-EXPIRED)
    
    ;; Record weather data
    (map-set weather-records
      { policy-id: policy-id, block-height: stacks-block-height }
      {
        temperature: temperature,
        rainfall: rainfall,
        humidity: humidity,
        timestamp: stacks-block-height,
        oracle: tx-sender
      }
    )
    
    (ok true)
  )
)

;; Process payout if threshold met
(define-public (process-payout (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) ERR-POLICY-NOT-FOUND))
      (weather (unwrap! (map-get? weather-records { policy-id: policy-id, block-height: stacks-block-height }) ERR-THRESHOLD-NOT-MET))
      (threshold-met (check-threshold-met policy weather))
    )
    ;; Verify policy hasn't been paid out
    (asserts! (not (get payout-processed policy)) ERR-PAYOUT-ALREADY-PROCESSED)
    (asserts! (get is-active policy) ERR-POLICY-EXPIRED)
    
    ;; Check if threshold met
    (asserts! threshold-met ERR-THRESHOLD-NOT-MET)
    
    ;; Process payout
    (try! (as-contract (stx-transfer? (get coverage-amount policy) tx-sender (get farmer policy))))
    
    ;; Update policy status
    (map-set policies
      { policy-id: policy-id }
      (merge policy { payout-processed: true, is-active: false })
    )
    
    ;; Update statistics
    (var-set total-payouts-made (+ (var-get total-payouts-made) (get coverage-amount policy)))
    
    (ok (get coverage-amount policy))
  )
)

;; Admin: Set oracle address
(define-public (set-oracle (new-oracle principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set oracle-address new-oracle)
    (ok true)
  )
)

;; Admin: Set risk factors for premium calculation
(define-public (set-risk-factor
  (location-lat int)
  (location-lon int)
  (event-type uint)
  (risk-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set risk-factors
      { location-lat: location-lat, location-lon: location-lon, event-type: event-type }
      { risk-multiplier: risk-multiplier }
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

;; Get weather record
(define-read-only (get-weather-record (policy-id uint) (block-height-param uint))
  (map-get? weather-records { policy-id: policy-id, block-height: block-height-param })
)

;; Get farmer's policies
(define-read-only (get-farmer-policy (farmer principal) (index uint))
  (map-get? farmer-policies { farmer: farmer, index: index })
)

(define-read-only (get-farmer-policy-count (farmer principal))
  (default-to u0 (get count (map-get? farmer-policy-count { farmer: farmer })))
)

;; Get statistics
(define-read-only (get-total-premiums)
  (var-get total-premiums-collected)
)

(define-read-only (get-total-payouts)
  (var-get total-payouts-made)
)

(define-read-only (get-oracle-address)
  (var-get oracle-address)
)

;; Private Functions

;; Calculate premium based on coverage and risk
(define-private (calculate-premium (coverage uint) (duration uint) (event-type uint))
  (let
    (
      (base-rate u5) ;; 5% base rate
      (duration-factor (/ duration u1000)) ;; Adjust for duration
    )
    (/ (* (* coverage base-rate) (+ u1 duration-factor)) u100)
  )
)

;; Check if weather threshold is met for payout
(define-private (check-threshold-met (policy (tuple (farmer principal) (premium uint) (coverage-amount uint) (start-block uint) (end-block uint) (location-lat int) (location-lon int) (crop-type (string-ascii 20)) (event-type uint) (threshold-value int) (is-active bool) (payout-processed bool))) (weather (tuple (temperature int) (rainfall uint) (humidity uint) (timestamp uint) (oracle principal))))
  (let
    (
      (event-type (get event-type policy))
      (threshold (get threshold-value policy))
    )
    (if (is-eq event-type EVENT-DROUGHT)
      ;; Drought: rainfall below threshold
      (< (to-int (get rainfall weather)) threshold)
      (if (is-eq event-type EVENT-FLOOD)
        ;; Flood: rainfall above threshold
        (> (to-int (get rainfall weather)) threshold)
        (if (is-eq event-type EVENT-EXTREME-HEAT)
          ;; Extreme heat: temperature above threshold
          (> (get temperature weather) threshold)
          ;; Frost: temperature below threshold
          (< (get temperature weather) threshold)
        )
      )
    )
  )
)

