;; Letter of Credit Executor Smart Contract
;; Automates letters of credit issuance, document verification, payment escrow, and dispute resolution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-already-exists (err u203))
(define-constant err-invalid-status (err u204))
(define-constant err-insufficient-funds (err u205))
(define-constant err-expired (err u206))
(define-constant err-documents-incomplete (err u207))
(define-constant err-dispute-active (err u208))

;; Status constants
(define-constant status-draft "draft")
(define-constant status-active "active")
(define-constant status-documents-submitted "documents-submitted")
(define-constant status-verified "verified")
(define-constant status-paid "paid")
(define-constant status-disputed "disputed")
(define-constant status-cancelled "cancelled")

;; Data Variables
(define-data-var credit-nonce uint u0)
(define-data-var document-nonce uint u0)
(define-data-var dispute-nonce uint u0)
(define-data-var total-credits-issued uint u0)
(define-data-var total-value-locked uint u0)

;; Data Maps

;; Letter of Credit records
(define-map letters-of-credit
  { credit-id: uint }
  {
    importer: principal,
    exporter: principal,
    issuing-bank: principal,
    amount: uint,
    currency: (string-ascii 10),
    issue-date: uint,
    expiry-date: uint,
    shipment-deadline: uint,
    status: (string-ascii 30),
    description: (string-ascii 256),
    incoterms: (string-ascii 20),
    partial-shipment-allowed: bool,
    payment-released: bool
  }
)

;; Document submissions
(define-map shipping-documents
  { document-id: uint }
  {
    credit-id: uint,
    submitter: principal,
    document-type: (string-ascii 50),
    document-hash: (buff 32),
    submission-date: uint,
    verified: bool,
    verifier: (optional principal),
    verification-date: uint
  }
)

;; Payment escrow tracking
(define-map escrow-accounts
  { credit-id: uint }
  {
    amount: uint,
    depositor: principal,
    deposit-date: uint,
    release-date: uint,
    released: bool,
    beneficiary: principal
  }
)

;; Dispute records
(define-map disputes
  { dispute-id: uint }
  {
    credit-id: uint,
    initiator: principal,
    reason: (string-ascii 256),
    filed-date: uint,
    status: (string-ascii 20),
    resolution: (string-ascii 256),
    resolved-date: uint,
    arbiter: (optional principal)
  }
)

;; Party authorizations
(define-map authorized-banks
  { bank-address: principal }
  {
    bank-name: (string-ascii 100),
    authorized: bool,
    registration-date: uint,
    credits-issued: uint
  }
)

;; Document requirements per credit
(define-map required-documents
  { credit-id: uint, doc-type: (string-ascii 50) }
  {
    required: bool,
    submitted: bool,
    verified: bool
  }
)

;; Read-only functions

(define-read-only (get-letter-of-credit (credit-id uint))
  (map-get? letters-of-credit { credit-id: credit-id })
)

(define-read-only (get-document (document-id uint))
  (map-get? shipping-documents { document-id: document-id })
)

(define-read-only (get-escrow (credit-id uint))
  (map-get? escrow-accounts { credit-id: credit-id })
)

(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

(define-read-only (get-bank-info (bank-address principal))
  (map-get? authorized-banks { bank-address: bank-address })
)

(define-read-only (get-document-requirement (credit-id uint) (doc-type (string-ascii 50)))
  (map-get? required-documents { credit-id: credit-id, doc-type: doc-type })
)

(define-read-only (get-total-credits)
  (var-get total-credits-issued)
)

(define-read-only (get-total-value-locked)
  (var-get total-value-locked)
)

;; Public functions

;; Register authorized bank
(define-public (register-bank (bank-address principal) (bank-name (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? authorized-banks { bank-address: bank-address })) err-already-exists)
    
    (map-set authorized-banks
      { bank-address: bank-address }
      {
        bank-name: bank-name,
        authorized: true,
        registration-date: block-height,
        credits-issued: u0
      }
    )
    
    (ok true)
  )
)

;; Issue letter of credit
(define-public (issue-credit
  (importer principal)
  (exporter principal)
  (amount uint)
  (currency (string-ascii 10))
  (expiry-date uint)
  (shipment-deadline uint)
  (description (string-ascii 256))
  (incoterms (string-ascii 20))
  (partial-shipment-allowed bool))
  (let
    (
      (credit-id (var-get credit-nonce))
      (bank-info (unwrap! (map-get? authorized-banks { bank-address: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized bank-info) err-unauthorized)
    (asserts! (> expiry-date block-height) err-invalid-status)
    (asserts! (> shipment-deadline block-height) err-invalid-status)
    
    (map-set letters-of-credit
      { credit-id: credit-id }
      {
        importer: importer,
        exporter: exporter,
        issuing-bank: tx-sender,
        amount: amount,
        currency: currency,
        issue-date: block-height,
        expiry-date: expiry-date,
        shipment-deadline: shipment-deadline,
        status: status-draft,
        description: description,
        incoterms: incoterms,
        partial-shipment-allowed: partial-shipment-allowed,
        payment-released: false
      }
    )
    
    ;; Update bank stats
    (map-set authorized-banks
      { bank-address: tx-sender }
      (merge bank-info { credits-issued: (+ (get credits-issued bank-info) u1) })
    )
    
    (var-set credit-nonce (+ credit-id u1))
    (var-set total-credits-issued (+ (var-get total-credits-issued) u1))
    
    (ok credit-id)
  )
)

;; Deposit funds into escrow
(define-public (deposit-escrow (credit-id uint))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get importer credit)) err-unauthorized)
    (asserts! (is-none (map-get? escrow-accounts { credit-id: credit-id })) err-already-exists)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? (get amount credit) tx-sender (as-contract tx-sender)))
    
    (map-set escrow-accounts
      { credit-id: credit-id }
      {
        amount: (get amount credit),
        depositor: tx-sender,
        deposit-date: block-height,
        release-date: u0,
        released: false,
        beneficiary: (get exporter credit)
      }
    )
    
    ;; Update credit status
    (map-set letters-of-credit
      { credit-id: credit-id }
      (merge credit { status: status-active })
    )
    
    (var-set total-value-locked (+ (var-get total-value-locked) (get amount credit)))
    
    (ok true)
  )
)

;; Set document requirements
(define-public (set-document-requirement 
  (credit-id uint)
  (doc-type (string-ascii 50))
  (required bool))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuing-bank credit)) err-unauthorized)
    
    (map-set required-documents
      { credit-id: credit-id, doc-type: doc-type }
      {
        required: required,
        submitted: false,
        verified: false
      }
    )
    
    (ok true)
  )
)

;; Submit shipping documents
(define-public (submit-document
  (credit-id uint)
  (document-type (string-ascii 50))
  (document-hash (buff 32)))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
      (document-id (var-get document-nonce))
    )
    (asserts! (is-eq tx-sender (get exporter credit)) err-unauthorized)
    (asserts! (is-eq (get status credit) status-active) err-invalid-status)
    (asserts! (<= block-height (get expiry-date credit)) err-expired)
    
    (map-set shipping-documents
      { document-id: document-id }
      {
        credit-id: credit-id,
        submitter: tx-sender,
        document-type: document-type,
        document-hash: document-hash,
        submission-date: block-height,
        verified: false,
        verifier: none,
        verification-date: u0
      }
    )
    
    ;; Mark document as submitted in requirements
    (match (map-get? required-documents { credit-id: credit-id, doc-type: document-type })
      requirement
        (map-set required-documents
          { credit-id: credit-id, doc-type: document-type }
          (merge requirement { submitted: true })
        )
      true
    )
    
    ;; Update credit status
    (map-set letters-of-credit
      { credit-id: credit-id }
      (merge credit { status: status-documents-submitted })
    )
    
    (var-set document-nonce (+ document-id u1))
    
    (ok document-id)
  )
)

;; Verify submitted document
(define-public (verify-document (document-id uint))
  (let
    (
      (document (unwrap! (map-get? shipping-documents { document-id: document-id }) err-not-found))
      (credit (unwrap! (map-get? letters-of-credit { credit-id: (get credit-id document) }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuing-bank credit)) err-unauthorized)
    (asserts! (not (get verified document)) err-invalid-status)
    
    (map-set shipping-documents
      { document-id: document-id }
      (merge document {
        verified: true,
        verifier: (some tx-sender),
        verification-date: block-height
      })
    )
    
    ;; Update requirement verification status
    (match (map-get? required-documents { credit-id: (get credit-id document), doc-type: (get document-type document) })
      requirement
        (map-set required-documents
          { credit-id: (get credit-id document), doc-type: (get document-type document) }
          (merge requirement { verified: true })
        )
      true
    )
    
    (ok true)
  )
)

;; Release payment to exporter
(define-public (release-payment (credit-id uint))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
      (escrow (unwrap! (map-get? escrow-accounts { credit-id: credit-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuing-bank credit)) err-unauthorized)
    (asserts! (is-eq (get status credit) status-documents-submitted) err-documents-incomplete)
    (asserts! (not (get released escrow)) err-invalid-status)
    
    ;; Transfer funds from contract to exporter
    (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get beneficiary escrow))))
    
    (map-set escrow-accounts
      { credit-id: credit-id }
      (merge escrow {
        released: true,
        release-date: block-height
      })
    )
    
    (map-set letters-of-credit
      { credit-id: credit-id }
      (merge credit {
        status: status-paid,
        payment-released: true
      })
    )
    
    (var-set total-value-locked (- (var-get total-value-locked) (get amount escrow)))
    
    (ok true)
  )
)

;; Initiate dispute
(define-public (initiate-dispute
  (credit-id uint)
  (reason (string-ascii 256)))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
      (dispute-id (var-get dispute-nonce))
    )
    (asserts! (or (is-eq tx-sender (get importer credit)) (is-eq tx-sender (get exporter credit))) err-unauthorized)
    (asserts! (not (is-eq (get status credit) status-paid)) err-invalid-status)
    
    (map-set disputes
      { dispute-id: dispute-id }
      {
        credit-id: credit-id,
        initiator: tx-sender,
        reason: reason,
        filed-date: block-height,
        status: "open",
        resolution: "",
        resolved-date: u0,
        arbiter: none
      }
    )
    
    (map-set letters-of-credit
      { credit-id: credit-id }
      (merge credit { status: status-disputed })
    )
    
    (var-set dispute-nonce (+ dispute-id u1))
    
    (ok dispute-id)
  )
)

;; Resolve dispute
(define-public (resolve-dispute
  (dispute-id uint)
  (resolution (string-ascii 256))
  (favor-party principal))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (credit (unwrap! (map-get? letters-of-credit { credit-id: (get credit-id dispute) }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status dispute) "open") err-invalid-status)
    
    (map-set disputes
      { dispute-id: dispute-id }
      (merge dispute {
        status: "resolved",
        resolution: resolution,
        resolved-date: block-height,
        arbiter: (some tx-sender)
      })
    )
    
    (map-set letters-of-credit
      { credit-id: (get credit-id dispute) }
      (merge credit { status: status-verified })
    )
    
    (ok true)
  )
)

;; Cancel letter of credit
(define-public (cancel-credit (credit-id uint))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
      (escrow (map-get? escrow-accounts { credit-id: credit-id }))
    )
    (asserts! (is-eq tx-sender (get issuing-bank credit)) err-unauthorized)
    (asserts! (not (is-eq (get status credit) status-paid)) err-invalid-status)
    
    ;; Refund escrow if exists
    (match escrow
      escrow-data
        (if (not (get released escrow-data))
          (begin
            (try! (as-contract (stx-transfer? (get amount escrow-data) tx-sender (get depositor escrow-data))))
            (var-set total-value-locked (- (var-get total-value-locked) (get amount escrow-data)))
          )
          false
        )
      true
    )
    
    (map-set letters-of-credit
      { credit-id: credit-id }
      (merge credit { status: status-cancelled })
    )
    
    (ok true)
  )
)

;; Update credit status manually (admin function)
(define-public (update-credit-status (credit-id uint) (new-status (string-ascii 30)))
  (let
    (
      (credit (unwrap! (map-get? letters-of-credit { credit-id: credit-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuing-bank credit)) err-unauthorized)
    
    (map-set letters-of-credit
      { credit-id: credit-id }
      (merge credit { status: new-status })
    )
    
    (ok true)
  )
)


;; title: letter-of-credit-executor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

