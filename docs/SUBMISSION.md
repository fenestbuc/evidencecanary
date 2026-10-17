# Submission pack (prepared, NOT filed)

Nothing here has been submitted. Every external submission needs the owner's explicit approval.

## Programme dates

| Item | Date | Status |
| --- | --- | --- |
| Orientation | 1 Oct 2026 | Confirmed (Atrium calendar invite) |
| Workshops 1–12 | 6 Oct – 12 Nov 2026 (Tue/Thu) | Confirmed (invites) |
| Hookathon office hours | 19 Nov, 26 Nov, 3 Dec 2026 | Confirmed (invites) |
| Hookathon window | 16 Nov – 3 Dec 2026 | Public schedule / Notion only, **not in Atrium email** |
| Final submission | 3 Dec 2026 | Public schedule only; **time zone and deadline unconfirmed** |
| Demo Day | 11 Dec 2026 | Public schedule only |
| Project lock-in | 10 Nov 2026 | **Internal planning date**; no official form found |

## Project lock-in fields (updated 17 Oct 2026)

- **Project:** EvidenceCanary
- **Team:** Vaibhav Sharma (solo)
- **Theme:** Active Management & Curation / Curated Liquidity
- **One-line pitch:** EvidenceCanary turns prospective, benchmark-relative performance evidence into enforceable
  Uniswap v4 capital ceilings for liquidity managers, instead of awarding capital on short-lived APY.
- **Summary:** A v4 `beforeAddLiquidity` hook, vault and controller trial each manager strategy version with canary
  capital against a matched hold-control over fixed epochs. Bounded benchmark-relative alpha updates an onchain
  anytime-valid e-process. Positive evidence unlocks challenge-delayed capital-ceiling increases; adverse evidence
  cuts rights immediately and makes de-allocation permissionless. Ordinary LPs are never gated and exits are never blocked.
- **Why Uniswap v4:** a single least-privilege hook callback plus owner/range/salt position keys let one vault run
  isolated treatment and production sleeves in the same pool and enforce that only authorised strategy capital enters.
- **Current stage:** Contracts implemented; 93 Foundry tests (unit, independent reference vectors, fuzz, invariant,
  adversarial, end-to-end) green in CI with Slither; full system rehearsed on a local chain. Testnet deployment
  pending. Mock oracle; not audited.
- **Repository:** github.com/fenestbuc/evidencecanary (private; share access with judges on request)

## Capstone abstract

> An allocator cannot infer durable liquidity-management skill from short-term APY. EvidenceCanary introduces a
> trial-to-capital process for Uniswap v4 curated liquidity. A manager strategy starts with bounded canary capital
> beside a matched hold-control holding the same starting inventory. Every fixed, non-overlapping epoch yields one
> full treatment-versus-control NAV observation at a single valuation snapshot, settled permissionlessly. An onchain
> bounded e-process governs challenge-delayed promotions to 25/50/75/100% capital ceilings and immediate
> reductions. Evidence is bound to an immutable strategy version. The hook uses one permission,
> `beforeAddLiquidity`, to admit only authorised vault-owned additions, leaving independent LPs and all exits
> untouched. The MVP is not a promise of profitable active LP management, immunity from oracle manipulation, or an
> audited investment product.

## Risk disclosures

See `docs/THREAT_MODEL.md` § Residual risks: valuation oracle (mock only), wash-volume subsidy (material), liveness
on close snapshots, guardian trust, exploration-slot DoS. Statistical results are synthetic.

## Draft reply to Atrium (owner to review and send)

To: team@atrium.academy (or reply in the "Week 1 Check-In" thread, adding team@atrium.academy)

> Subject: Re: Week 1 Check-In — Vaibhav Sharma (UHI11)
>
> Hi Regina,
>
> Thanks for checking in, and sorry for the slow reply. I think a few items show as missing because of a naming mismatch:
>
> - **LMS:** I've accepted the Atrium Learn invitation and can access the Uniswap Hook Incubator course with [YOUR ATRIUM EMAIL].
> - **Discord:** I've joined the UHI server (username: [YOUR DISCORD HANDLE]).
> - **Orientation and Workshop 1:** I attended both live as **"Vaibhav | Kubar"** on Zoom and will keep that name. Could you update your records to match?
>
> Could you also let me know where the UHI11 project lock-in form and project code will be announced, and confirm the official Hookathon submission deadline (including time zone)?
>
> Thanks!
> Vaibhav Sharma
