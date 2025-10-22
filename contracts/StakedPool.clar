;; File: contracts/StakedPool.clar
;; -------------------------------------------------
;; Reputation-Staked Moderation (RSM)
;; Purpose: community moderation & action approval governed by reputation-weighted votes.
;; -------------------------------------------------

;; ------------------
;; Error/constants
;; ------------------
(define-constant err-not-owner (err u100))
(define-constant err-not-registered (err u101))
(define-constant err-already-moderator (err u102)) ;; kept for compatibility (unused)
(define-constant err-not-moderator (err u103)) ;; kept for compatibility (unused)
(define-constant err-insufficient-rep (err u104))
(define-constant err-action-exists (err u105))
(define-constant err-action-closed (err u106))
(define-constant err-slash-failed (err u107)) ;; kept for compatibility (unused)
(define-constant err-already-voted (err u108))
(define-constant err-bad-arg (err u109))

;; Reasonable upper bound for voting window duration (about ~10k blocks)
(define-constant max-duration u10000)

;; ------------------
(define-data-var owner principal tx-sender)
(define-data-var total-rep uint u0)
(define-data-var inflation-rate uint u1)
(define-data-var vote-cost uint u1)

;; ------------------
;; Data maps
;; ------------------
;; contributors store each user's rep balance and last-active height
(define-map contributors
  { addr: principal }
  {
    rep: uint,
    last-active: uint,
  }
)

;; moderators store each moderator's staked rep and start block
(define-map moderators
  { addr: principal }
  {
    staked: uint,
    since: uint,
  }
)

;; actions for moderation proposals
(define-map mod-actions
  { id: uint }
  {
    proposer: principal,
    payload-hash: (buff 32),
    yes: uint,
    no: uint,
    open-until: uint,
  }
)

;; voter registry for each action
(define-map mod-votes
  {
    id: uint,
    voter: principal,
  }
  { voted: bool }
)

;; ------------------
;; Read-only helpers
;; ------------------
(define-read-only (get-owner)
  (ok (var-get owner))
)

(define-read-only (get-rep-of (p principal))
  (match (map-get? contributors { addr: p })
    entry (ok entry)
    (ok {
      rep: u0,
      last-active: u0,
    })
  )
)

(define-read-only (is-moderator (p principal))
  (is-some (map-get? moderators { addr: p }))
)

;; ------------------
;; Public functions
;; ------------------

;; Register contribution => earn reputation points
;; Safety: require rep-amount > 0
;; Accounting: total-rep increases by rep-amount
(define-public (register-contribution
    (evidence (buff 32))
    (rep-amount uint)
  )
  (if (is-eq rep-amount u0)
    err-bad-arg
    (let ((maybe (map-get? contributors { addr: tx-sender })))
      (match maybe
        entry (let ((new-rep (+ (get rep entry) rep-amount)))
          (map-set contributors { addr: tx-sender } {
            rep: new-rep,
            last-active: stacks-block-height,
          })
          (var-set total-rep (+ (var-get total-rep) rep-amount))
          (ok true)
        )
        (begin
          (map-set contributors { addr: tx-sender } {
            rep: rep-amount,
            last-active: stacks-block-height,
          })
          (var-set total-rep (+ (var-get total-rep) rep-amount))
          (ok true)
        )
      )
    )
  )
)

;; Stake reputation to become a moderator (supports top-ups)
;; Safety: require stake-amount > 0 and sufficient rep
;; Accounting: staking moves rep to staked; total-rep unchanged
(define-public (stake-moderator (stake-amount uint))
  (if (is-eq stake-amount u0)
    err-bad-arg
    (match (map-get? contributors { addr: tx-sender })
      c (let ((rep (get rep c)))
        (if (< rep stake-amount)
          err-insufficient-rep
          (let ((new-rep (- rep stake-amount)))
            ;; deduct from contributor balance and update last-active
            (map-set contributors { addr: tx-sender } {
              rep: new-rep,
              last-active: stacks-block-height,
            })
            ;; add to moderator staked (top-up if exists)
            (match (map-get? moderators { addr: tx-sender })
              m (map-set moderators { addr: tx-sender } {
                staked: (+ (get staked m) stake-amount),
                since: (get since m),
              })
              (map-set moderators { addr: tx-sender } {
                staked: stake-amount,
                since: stacks-block-height,
              })
            )
            (ok true)
          )
        )
      )
      err-not-registered
    )
  )
)

;; Propose a new moderation action
;; Safety: require 0 < duration <= max-duration; unique id
(define-public (propose-action
    (id uint)
    (payload (buff 32))
    (duration uint)
  )
  (if (or (is-eq duration u0) (> duration max-duration))
    err-bad-arg
    (if (is-some (map-get? mod-actions { id: id }))
      err-action-exists
      (begin
        (map-set mod-actions { id: id } {
          proposer: tx-sender,
          payload-hash: payload,
          yes: u0,
          no: u0,
          open-until: (+ stacks-block-height duration),
        })
        (ok true)
      )
    )
  )
)

;; Vote on moderation action (yes/no)
;; Safety: close window when block-height >= open-until; require registered & sufficient rep; prevent double-vote
;; Accounting: burn vote-cost from contributor rep and reduce total-rep by cost
(define-public (vote-action
    (id uint)
    (support bool)
  )
  (match (map-get? mod-actions { id: id })
    a (if (>= stacks-block-height (get open-until a))
      err-action-closed
      (if (is-some (map-get? mod-votes {
          id: id,
          voter: tx-sender,
        }))
        err-already-voted
        (let ((cost (var-get vote-cost)))
          (match (map-get? contributors { addr: tx-sender })
            c (let ((rep (get rep c)))
              (if (< rep cost)
                err-insufficient-rep
                (begin
                  ;; deduct voter cost, update last-active and total-rep (burn)
                  (map-set contributors { addr: tx-sender } {
                    rep: (- rep cost),
                    last-active: stacks-block-height,
                  })
                  (var-set total-rep (- (var-get total-rep) cost))
                  ;; record vote
                  (map-set mod-votes {
                    id: id,
                    voter: tx-sender,
                  } { voted: true }
                  )
                  ;; update tallies with a single write
                  (let (
                      (new-yes (if support
                        (+ (get yes a) u1)
                        (get yes a)
                      ))
                      (new-no (if support
                        (get no a)
                        (+ (get no a) u1)
                      ))
                    )
                    (map-set mod-actions { id: id } {
                      proposer: (get proposer a),
                      payload-hash: (get payload-hash a),
                      yes: new-yes,
                      no: new-no,
                      open-until: (get open-until a),
                    })
                    (ok true)
                  )
                )
              )
            )
            err-not-registered
          )
        )
      )
    )
    err-action-closed
  )
)

;; Resolve action (after window closes)
;; Accounting: on success, mint inflation-rate to proposer and increase total-rep
;;             on failure with moderator proposer, slash staked and decrease total-rep by penalty
(define-public (resolve-action (id uint))
  (match (map-get? mod-actions { id: id })
    a (if (< stacks-block-height (get open-until a))
      err-action-closed
      (let (
          (yes (get yes a))
          (no (get no a))
          (p (get proposer a))
        )
        (if (> yes no)
          (begin
            ;; reward proposer with inflation rep (mint)
            (let ((reward (var-get inflation-rate)))
              (match (map-get? contributors { addr: p })
                e (map-set contributors { addr: p } {
                  rep: (+ (get rep e) reward),
                  last-active: stacks-block-height,
                })
                (map-set contributors { addr: p } {
                  rep: reward,
                  last-active: stacks-block-height,
                })
              )
              (var-set total-rep (+ (var-get total-rep) reward))
            )
            (map-delete mod-actions { id: id })
            (ok true)
          )
          (begin
            ;; penalize proposer if moderator (slash staked)
            (match (map-get? moderators { addr: p })
              m (let (
                  (staked (get staked m))
                  (vc (var-get vote-cost))
                  (penalty (if (> staked vc)
                    vc
                    staked
                  ))
                )
                ;; reduce staked and total supply by penalty
                (map-set moderators { addr: p } {
                  staked: (- staked penalty),
                  since: (get since m),
                })
                (var-set total-rep (- (var-get total-rep) penalty))
                (map-delete mod-actions { id: id })
                (ok true)
              )
              (begin
                (map-delete mod-actions { id: id })
                (ok true)
              )
            )
          )
        )
      )
    )
    err-action-closed
  )
)

;; Admin control: update inflation rate or vote cost
(define-public (set-params
    (new-inflation uint)
    (new-cost uint)
  )
  (if (is-eq tx-sender (var-get owner))
    (begin
      (var-set inflation-rate new-inflation)
      (var-set vote-cost new-cost)
      (ok true)
    )
    err-not-owner
  )
)
