# Course exercise (Gate E): range limit-order hook

UHI11 Week-2 "liquidity operator / limit order" example, rebuilt as a small, self-contained hook.
It is deliberately separate from EvidenceCanary (`src/course/` only) and is **not audited**.

- Contract: `src/course/RangeLimitOrderHook.sol`
- Tests: `test/course/RangeLimitOrderHook.t.sol` (real v4 `PoolManager` from `test/utils/BaseTest.sol`)
- Reference: OpenZeppelin `lib/uniswap-hooks/src/general/LimitOrderHook.sol` (read for design only; this is a
  smaller educational rewrite).

## What it does

1. **Place.** `place(key, tickLower, zeroForOne, liquidity)` adds liquidity to the one-tick-spacing range
   `[tickLower, tickLower + tickSpacing)`. Selling token0 (`zeroForOne = true`) requires the range to be strictly
   above the current tick; selling token1 requires it to be at or below. Either way the deposit is single-sided.
   An in-range or wrong-side order reverts with `WrongSide`. The hook owns the position: it calls
   `PoolManager.unlock`, then `modifyLiquidity`, pulls the user's token and settles.
2. **Fill.** `afterInitialize` records the starting tick. `afterSwap` compares the new tick with the last one and
   walks the tick-spacings that were crossed. If the price has moved *fully through* an order's range, the position
   now holds only the other token. The hook removes that liquidity (it is already inside the swapper's unlock) and
   takes the proceeds, which are the other token plus accrued fees. A price that only enters the range does not
   fill the order.
3. **Claim / cancel.** Owners of a filled epoch call `withdraw(epoch)` for a pro-rata share. Owners of an unfilled
   epoch call `cancel(epoch)` to get their principal back plus a pro-rata share of accrued fees. If the price is
   inside the range at that moment, the principal comes back as a mix of both tokens.

Orders for the same (pool, range, direction) share one **epoch**. Each epoch is one hook-owned position with
`salt = epochId`, so a range can be reused after it fills without mixing old and new owners.

Permissions: `afterInitialize` and `afterSwap` only. `BaseHook` checks these against the address bits at
construction, and the tests deploy at `AFTER_INITIALIZE_FLAG | AFTER_SWAP_FLAG`.

## Run

```bash
git submodule update --init --recursive
forge test --match-path 'test/course/*'   # 11 tests incl. 1 fuzz (256 runs)
forge test                                # full suite stays green
forge build --sizes                       # RangeLimitOrderHook runtime ~10.8 KB (< 24,576)
forge fmt --check
```

Covered by the tests:
- a sell-token0 order fills when the price crosses above it, and the owner claims token1 equal to the principal
  plus a small fee
- a sell-token1 order fills when the price crosses below it
- an uncrossed order can be cancelled for its original token (within 2 wei)
- in-range, wrong-side, misaligned and zero orders revert
- two users in the same range receive pro-rata payouts (1:3)
- a partial cross does not fill, and a later cancel returns a mix of both tokens
- a filled order cannot be cancelled
- swaps return deltas identical to an equivalent hookless pool, and ordinary LP add/remove works
- fuzz: random sizes and directions; hook balances always cover the claimable totals, and the totals are paid
  out in full

## Limitations

- **Gas loop.** `afterSwap` costs gas linear in the number of tick-spacings crossed while orders are open. It is
  skipped when a pool has no open orders. A very large move can make swaps expensive, which is a griefing and DoS
  surface. Production designs use tick bitmaps.
- ERC20 currencies only (no native ETH). No slippage or deadline parameters. No hook-data routing.
- Rounding: deposits round up and withdrawals round down, so owners lose at most a few wei. Dust from pro-rata
  division goes to the last claimer of an epoch.
- Fees credited while topping up an epoch, or on cancel, go to the epoch's owners pro-rata by liquidity, not by
  time-in-position.
- A "fill" is a range order: the effective price is the range's average price, not an exact limit price. The
  fill happens only after the price fully exits the range.
- Not audited. Educational only. Do not deploy with real funds.

## Implication for EvidenceCanary-style active management

A hook-owned position in v4 is identified by `(owner = hook, tickLower, tickUpper, salt)`. This exercise uses
the salt (`epochId`) to keep two cohorts in the *same* range from sharing fee growth or principal. EvidenceCanary
needs the same separation between its **treatment** sleeve and its **production** sleeve: they must be distinct
`(owner, range, salt)` positions, or their fees and principal become indistinguishable on-chain, and any
treatment-vs-control comparison is contaminated.

A related point: a fill (or any range repositioning) converts inventory, because the order ends up holding the
other token. Fees are only a small add-on to that conversion; in the tests, proceeds are about the principal plus
less than 0.4%. A repositioning strategy should therefore be judged on **full NAV** (both tokens marked at the
same price) against a passive hold control, not on fees collected.
