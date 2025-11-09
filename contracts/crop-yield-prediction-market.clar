;; title: crop-yield-prediction-market
;; version: 1.0.0
;; summary: Decentralized futures market and community risk pools for agricultural yields
;; description: Enables farmers to hedge risks, trade commodities, and pool insurance costs

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-CONTRACT-NOT-FOUND (err u201))
(define-constant ERR-INSUFFICIENT-BALANCE (err u202))
(define-constant ERR-INVALID-AMOUNT (err u203))
(define-constant ERR-MARKET-CLOSED (err u204))
(define-constant ERR-POSITION-NOT-FOUND (err u205))
(define-constant ERR-POOL-NOT-FOUND (err u206))
(define-constant ERR-ALREADY-MEMBER (err u207))
(define-constant ERR-INVALID-FORECAST (err u208))
(define-constant ERR-SETTLEMENT-FAILED (err u209))

;; Market status
(define-constant STATUS-OPEN u1)
(define-constant STATUS-CLOSED u2)
(define-constant STATUS-SETTLED u3)

;; Data Variables
(define-data-var contract-nonce uint u0)
(define-data-var market-nonce uint u0)
(define-data-var pool-nonce uint u0)
(define-data-var total-volume-traded uint u0)

;; Data Maps

;; Supply chain contracts
(define-map supply-contracts
  { contract-id: uint }
  {
    farmer: principal,
    buyer: principal,
    crop-type: (string-ascii 20),
    quantity: uint,
    price-per-unit: uint,
    delivery-block: uint,
    is-fulfilled: bool,
    is-active: bool
  }
)

;; Futures markets for crop yields
(define-map futures-markets
  { market-id: uint }
  {
    crop-type: (string-ascii 20),
    season-year: uint,
    total-contracts: uint,
    volume: uint,
    avg-price: uint,
    status: uint,
    settlement-block: uint,
    actual-yield: uint
  }
)

;; Trader positions in futures markets
(define-map market-positions
  { market-id: uint, trader: principal }
  {
    contracts-long: uint,
    contracts-short: uint,
    entry-price: uint,
    collateral: uint
  }
)

;; Community risk pools
(define-map risk-pools
  { pool-id: uint }
  {
    name: (string-ascii 30),
    total-members: uint,
    total-contributions: uint,
    total-payouts: uint,
    is-active: bool,
    min-contribution: uint
  }
)

;; Pool memberships
(define-map pool-members
  { pool-id: uint, member: principal }
  {
    contribution: uint,
    claims-filed: uint,
    payouts-received: uint,
    join-block: uint
  }
)

;; Yield forecasts from IoT/AI
(define-map yield-forecasts
  { forecast-id: uint }
  {
    crop-type: (string-ascii 20),
    location-lat: int,
    location-lon: int,
    predicted-yield: uint,
    confidence-level: uint,
    forecast-block: uint,
    data-source: principal
  }
)

;; Public Functions

;; Create supply chain contract between farmer and buyer
(define-public (create-supply-contract
  (buyer principal)
  (crop-type (string-ascii 20))
  (quantity uint)
  (price-per-unit uint)
  (delivery-block uint))
  (let
    (
      (contract-id (+ (var-get contract-nonce) u1))
      (farmer tx-sender)
    )
    ;; Validate parameters
    (asserts! (and (> quantity u0) (> price-per-unit u0)) ERR-INVALID-AMOUNT)
    (asserts! (> delivery-block stacks-block-height) ERR-INVALID-AMOUNT)
    
    ;; Create contract
    (map-set supply-contracts
      { contract-id: contract-id }
      {
        farmer: farmer,
        buyer: buyer,
        crop-type: crop-type,
        quantity: quantity,
        price-per-unit: price-per-unit,
        delivery-block: delivery-block,
        is-fulfilled: false,
        is-active: true
      }
    )
    
    (var-set contract-nonce contract-id)
    (ok contract-id)
  )
)

;; Buyer fulfills supply contract
(define-public (fulfill-supply-contract (contract-id uint))
  (let
    (
      (contract (unwrap! (map-get? supply-contracts { contract-id: contract-id }) ERR-CONTRACT-NOT-FOUND))
      (total-payment (* (get quantity contract) (get price-per-unit contract)))
    )
    ;; Verify caller is buyer
    (asserts! (is-eq tx-sender (get buyer contract)) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active contract) ERR-MARKET-CLOSED)
    
    ;; Transfer payment to farmer
    (try! (stx-transfer? total-payment tx-sender (get farmer contract)))
    
    ;; Mark contract as fulfilled
    (map-set supply-contracts
      { contract-id: contract-id }
      (merge contract { is-fulfilled: true, is-active: false })
    )
    
    (ok total-payment)
  )
)

;; Create futures market for crop yield
(define-public (create-futures-market
  (crop-type (string-ascii 20))
  (season-year uint)
  (settlement-block uint))
  (let
    (
      (market-id (+ (var-get market-nonce) u1))
    )
    ;; Only admin can create markets
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> settlement-block stacks-block-height) ERR-INVALID-AMOUNT)
    
    (map-set futures-markets
      { market-id: market-id }
      {
        crop-type: crop-type,
        season-year: season-year,
        total-contracts: u0,
        volume: u0,
        avg-price: u0,
        status: STATUS-OPEN,
        settlement-block: settlement-block,
        actual-yield: u0
      }
    )
    
    (var-set market-nonce market-id)
    (ok market-id)
  )
)

;; Open long position in futures market
(define-public (open-long-position
  (market-id uint)
  (contracts uint)
  (price uint)
  (collateral uint))
  (let
    (
      (market (unwrap! (map-get? futures-markets { market-id: market-id }) ERR-MARKET-CLOSED))
      (existing-position (default-to 
        { contracts-long: u0, contracts-short: u0, entry-price: u0, collateral: u0 }
        (map-get? market-positions { market-id: market-id, trader: tx-sender })
      ))
    )
    ;; Verify market is open
    (asserts! (is-eq (get status market) STATUS-OPEN) ERR-MARKET-CLOSED)
    (asserts! (> contracts u0) ERR-INVALID-AMOUNT)
    
    ;; Lock collateral
    (try! (stx-transfer? collateral tx-sender (as-contract tx-sender)))
    
    ;; Update position
    (map-set market-positions
      { market-id: market-id, trader: tx-sender }
      {
        contracts-long: (+ (get contracts-long existing-position) contracts),
        contracts-short: (get contracts-short existing-position),
        entry-price: price,
        collateral: (+ (get collateral existing-position) collateral)
      }
    )
    
    ;; Update market statistics
    (map-set futures-markets
      { market-id: market-id }
      (merge market {
        total-contracts: (+ (get total-contracts market) contracts),
        volume: (+ (get volume market) (* contracts price))
      })
    )
    
    (var-set total-volume-traded (+ (var-get total-volume-traded) (* contracts price)))
    (ok true)
  )
)

;; Create community risk pool
(define-public (create-risk-pool
  (name (string-ascii 30))
  (min-contribution uint))
  (let
    (
      (pool-id (+ (var-get pool-nonce) u1))
    )
    (asserts! (> min-contribution u0) ERR-INVALID-AMOUNT)
    
    (map-set risk-pools
      { pool-id: pool-id }
      {
        name: name,
        total-members: u0,
        total-contributions: u0,
        total-payouts: u0,
        is-active: true,
        min-contribution: min-contribution
      }
    )
    
    (var-set pool-nonce pool-id)
    (ok pool-id)
  )
)

;; Join risk pool
(define-public (join-risk-pool (pool-id uint) (contribution uint))
  (let
    (
      (pool (unwrap! (map-get? risk-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
      (existing-member (map-get? pool-members { pool-id: pool-id, member: tx-sender }))
    )
    ;; Verify pool is active and contribution meets minimum
    (asserts! (get is-active pool) ERR-MARKET-CLOSED)
    (asserts! (>= contribution (get min-contribution pool)) ERR-INSUFFICIENT-BALANCE)
    (asserts! (is-none existing-member) ERR-ALREADY-MEMBER)
    
    ;; Transfer contribution to pool
    (try! (stx-transfer? contribution tx-sender (as-contract tx-sender)))
    
    ;; Add member
    (map-set pool-members
      { pool-id: pool-id, member: tx-sender }
      {
        contribution: contribution,
        claims-filed: u0,
        payouts-received: u0,
        join-block: stacks-block-height
      }
    )
    
    ;; Update pool statistics
    (map-set risk-pools
      { pool-id: pool-id }
      (merge pool {
        total-members: (+ (get total-members pool) u1),
        total-contributions: (+ (get total-contributions pool) contribution)
      })
    )
    
    (ok true)
  )
)

;; Submit yield forecast
(define-public (submit-yield-forecast
  (crop-type (string-ascii 20))
  (location-lat int)
  (location-lon int)
  (predicted-yield uint)
  (confidence-level uint))
  (let
    (
      (forecast-id (+ (var-get contract-nonce) u1))
    )
    ;; Validate forecast parameters
    (asserts! (and (> predicted-yield u0) (<= confidence-level u100)) ERR-INVALID-FORECAST)
    
    (map-set yield-forecasts
      { forecast-id: forecast-id }
      {
        crop-type: crop-type,
        location-lat: location-lat,
        location-lon: location-lon,
        predicted-yield: predicted-yield,
        confidence-level: confidence-level,
        forecast-block: stacks-block-height,
        data-source: tx-sender
      }
    )
    
    (ok forecast-id)
  )
)

;; Read-Only Functions

(define-read-only (get-supply-contract (contract-id uint))
  (map-get? supply-contracts { contract-id: contract-id })
)

(define-read-only (get-futures-market (market-id uint))
  (map-get? futures-markets { market-id: market-id })
)

(define-read-only (get-market-position (market-id uint) (trader principal))
  (map-get? market-positions { market-id: market-id, trader: trader })
)

(define-read-only (get-risk-pool (pool-id uint))
  (map-get? risk-pools { pool-id: pool-id })
)

(define-read-only (get-pool-member (pool-id uint) (member principal))
  (map-get? pool-members { pool-id: pool-id, member: member })
)

(define-read-only (get-yield-forecast (forecast-id uint))
  (map-get? yield-forecasts { forecast-id: forecast-id })
)

(define-read-only (get-total-volume-traded)
  (var-get total-volume-traded)
)

;; Private Functions

(define-private (calculate-settlement-amount (contracts uint) (entry-price uint) (settlement-price uint))
  (if (> settlement-price entry-price)
    (* contracts (- settlement-price entry-price))
    u0
  )
)

