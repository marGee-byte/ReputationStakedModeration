# StakedPool.clar — Reputation‑Staked Moderation (RSM)

A Clarity smart contract implementing a lightweight, sybil‑resistant governance mechanism using non‑transferable “reputation” points. Contributors earn reputation, can stake to become moderators, propose actions, and vote on proposals. Outcomes mint rewards or slash staked rep, aligning incentives for good proposals.

This README covers purpose, data model, public/read‑only functions, errors, usage workflows, and security considerations.



## Key Concepts

- Reputation (rep)
  - Non‑transferable points tracked by the contract.
  - Minted via contributions and successful proposals; burned on voting and moderator slashing.
- Contributors
  - Principals with a rep balance and last activity height.
- Moderators
  - Contributors who moved some of their rep into “staked” rep. Staked rep can be slashed when their proposal fails.
- Proposals (Actions)
  - Entries with proposer, payload hash, voting window, and yes/no tallies.
- Voting
  - One account = one vote per action (no weighting by rep). Casting a vote costs a fixed amount of rep, which is burned.



## Parameters and Constants

- max-duration: u10000 (upper bound on voting window)
- Contract variables:
  - owner: principal (deployer by default)
  - total-rep: uint (total supply of rep, includes circulating + staked)
  - inflation-rate: uint (reward minted to a successful proposer)
  - vote-cost: uint (rep cost burned per vote)



## Storage Layout

- contributors: { addr: principal } -> { rep: uint, last-active: uint }
- moderators: { addr: principal } -> { staked: uint, since: uint }
- mod-actions: { id: uint } -> { proposer: principal, payload-hash: (buff 32), yes: uint, no: uint, open-until: uint }
- mod-votes: { id: uint, voter: principal } -> { voted: bool }



## Errors

- err-not-owner: u100
- err-not-registered: u101
- err-already-moderator: u102 (reserved/unused)
- err-not-moderator: u103 (reserved/unused)
- err-insufficient-rep: u104
- err-action-exists: u105
- err-action-closed: u106 (also returned for “not found”)
- err-slash-failed: u107 (reserved/unused)
- err-already-voted: u108
- err-bad-arg: u109



## Read‑only Functions

- get-owner() -> (response principal bool)
  - Returns contract owner.
- get-rep-of(p: principal) -> (response {rep: uint, last-active: uint} bool)
  - Returns contributor entry or {rep: u0, last-active: u0}.
- is-moderator(p: principal) -> bool
  - True if p is a moderator.



## Public Functions

1) register-contribution(evidence: (buff 32), rep-amount: uint) -> (response bool uint)
- Use to mint reputation for a contributor.
- Requires rep-amount > 0.
- Effects:
  - Increases contributor rep by rep-amount.
  - Increments total-rep by rep-amount (mint).
  - Updates last-active to current block.

2) stake-moderator(stake-amount: uint) -> (response bool uint)
- Stake contributor rep to become a moderator or top up existing stake.
- Requires stake-amount > 0 and caller has sufficient contributor rep.
- Effects:
  - Deducts from contributor rep, adds to moderators.staked.
  - total-rep unchanged (pure reallocation).
  - Sets since to current block on first stake; preserves since on top-ups.

3) propose-action(id: uint, payload: (buff 32), duration: uint) -> (response bool uint)
- Create a proposal/action for moderation.
- Requires 0 < duration <= max-duration and unused id.
- Effects:
  - Records action with open-until = block + duration, yes/no = 0.

4) vote-action(id: uint, support: bool) -> (response bool uint)
- Cast a yes/no vote on an open action.
- Requirements:
  - Action exists and now < open-until.
  - Caller hasn’t already voted on this action.
  - Caller is a registered contributor with rep >= vote-cost.
- Effects:
  - Deducts vote-cost from contributor rep and burns it from total-rep.
  - Records vote and increments yes or no by 1.

5) resolve-action(id: uint) -> (response bool uint)
- Resolve an action after the voting window has closed.
- Requirements:
  - Action exists and now >= open-until.
- Effects:
  - If yes > no: mint inflation-rate to proposer’s contributor balance; increase total-rep.
  - Else:
    - If proposer is a moderator: slash min(staked, vote-cost) from their staked; decrease total-rep by same amount.
    - If proposer is not a moderator: no penalty.
  - Deletes the action entry.

6) set-params(new-inflation: uint, new-cost: uint) -> (response bool uint)
- Owner‑only admin call.
- Updates inflation-rate and vote-cost.



## Tokenomics Summary

- Minting:
  - register-contribution(rep-amount)
  - resolve-action success: +inflation-rate to proposer
- Burning:
  - vote-action: -vote-cost per voter
  - resolve-action fail with moderator proposer: -min(staked, vote-cost) from total supply via slashing
- Staking:
  - Moves rep from contributor to moderator staked (supply unchanged)

Note: Votes are not reputation‑weighted; rep gates participation and imposes cost.



## Typical Workflows

1) Earning Reputation
- Call register-contribution(evidence, rep-amount > 0).
- Your rep balance increases, total supply increases.

2) Becoming a Moderator
- Ensure you have rep >= desired stake.
- Call stake-moderator(stake-amount > 0).
- Your contributor rep decreases; your staked rep increases.

3) Proposing an Action
- Choose a unique id and compute payload hash externally.
- Call propose-action(id, payload-hash, duration where 0 < duration <= max-duration).

4) Voting on an Action
- Ensure you have rep >= vote-cost and haven’t already voted on this id.
- Call vote-action(id, true|false).
- Your rep decreases by vote-cost, and supply burns by vote-cost.

5) Resolving an Action
- After open-until passes, call resolve-action(id).
- If passed: proposer receives inflation-rate rep (mint).
- If failed and proposer is a moderator: staked slashed by min(staked, vote-cost) and total supply decreases.

6) Admin Tuning
- Owner can call set-params(new-inflation, new-cost) to tune vote cost and proposer reward.



## Design Choices and Implications

- Non‑transferable reputation: no transfer function; only minted/burned/slashed per rules.
- Fixed‑cost, one‑person‑one‑vote:
  - Vote power is not weighted by rep; rep acts as a participation budget.
- Privacy/UX tradeoff:
  - err-action-closed is returned both when action is closed or missing, avoiding existence leaks but requiring clients to handle ambiguity.
- No unstake function:
  - Staking is currently one‑way except for slashing on failures. Additions can introduce timed or governed unstaking.



## Client Integration Tips

- Track your rep with get-rep-of(tx-sender) before voting or staking.
- Handle err-action-closed as “invalid to vote/resolve now,” irrespective of whether it’s missing or closed.
- Always check mod-actions[id].open-until off‑chain via read‑only call patterns if you index actions externally.
- Use payload-hash to bind off‑chain content to a proposal.



## Example Call Sequences

- Register, Stake, Propose, Vote, Resolve:
  - register-contribution(sha256("contribA"), u100)
  - stake-moderator(u50)
  - propose-action(u1, sha256("change-X"), u100)
  - vote-action(u1, true)   ; other users do the same
  - resolve-action(u1)       ; after window closes

- Simple Voting by Non‑Moderator:
  - register-contribution(sha256("contribB"), u10)
  - vote-action(u2, false)
  - resolve-action(u2) by anyone after close



## Security and Operational Notes

- Reentrancy: Clarity is non‑reentrant; state writes are explicit and atomic.
- Spam resistance: Voting burns rep; proposals cost nothing directly. Consider adding:
  - Proposal deposit/slashing or proposer min‑stake to curb spam.
- Governance tuning:
  - Misconfigured vote-cost may deter participation or allow trivial spamming (if too low).
  - inflation-rate should be set relative to expected voting costs and desired growth of total-rep.
- Moderator risk:
  - Moderators proposing low‑quality actions risk slashing. This aligns incentives toward responsible proposals.
- Upgradability:
  - No explicit upgrade path in this contract. Owner can only tune parameters, not logic.



## Potential Extensions

- Unstake functionality with cooldown and queue.
- Weighted voting (by contributor rep or staked rep).
- Distinct errors for “not found” vs “closed” to improve UX.
- Events/logging (via prints) for easier indexing.
- Proposal deposits and refundable bonds based on outcome.



## Deployment and Ownership

- On deploy, owner defaults to the deployer (tx-sender). Consider transferring ownership to a DAO controller if needed.
- After deployment, use set-params to tune inflation-rate and vote-cost.



## Testing Checklist

- register-contribution increases contributor rep and total-rep.
- stake-moderator moves rep to staked and preserves total-rep.
- propose-action rejects duplicate ids and invalid durations.
- vote-action:
  - rejects when closed or duplicate vote,
  - burns vote-cost,
  - requires sufficient rep and registration.
- resolve-action:
  - success path mints to proposer,
  - failure path slashes moderator proposer,
  - deletes action.
- set-params only callable by owner.



License: MIT (or your proj
