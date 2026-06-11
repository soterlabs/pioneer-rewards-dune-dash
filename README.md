# Keel Pioneer Rewards – Dune Dash

Tracks the weekly **SSR-derived rewards** accruing to the **Keel Pioneer** cohort — all USDS holders on Solana **not** in Keel's tracked integration-partner set.

> **Dashboard: [Keel Pioneer Rewards — dune.com/openmsc/keel-pioneer-rewards](https://dune.com/openmsc/keel-pioneer-rewards)**

The dashboard is a simplified monthly summary (headline table only — the Apr 2026 row is cumulative from 30 Mar 2026 through 30 Apr 2026, then per month, current month month-to-date, plus a Total row). The detailed weekly/SSR queries below remain public on Dune for drill-down.

## What "Pioneer" means

Each week Sky (via the Keel prime) pays integrations the equivalent of [SSR](https://docs.sky.money/sky-token-rewards/sky-savings-rate-ssr) yield on the USDS they hold on Solana. The **Pioneer** bucket is the residual: everything not held by a tracked partner.

```
pioneer_balance(hour) = max(0, total_solana_usds_supply − Σ tracked_partner_balances)
reward_hour           = pioneer_balance × ssr_apy / 8760          (linear)
weekly_reward         = Σ reward_hour over the Mon→Sun UTC week (168 h)
```

Tracked partners subtracted from the residual (USDS-source owner addresses):

| Partner | Address (owner) |
|---|---|
| kamino (main) | `9DrvZvyWh1HuAoZxvYWMvkf2XCzryCpGgHqrMjyDWpmo` |
| maple | `6QbtpY2jDNcncRFmVf343NThnCdaY8gCAsYATPnYQR9g` |
| onre | `FsvTiXTUFDc4aLbrov4PrvDTjXCWCniL1dxTUkZ1T2ss` |
| huma | `B5WhxpGmV5BfJnRBpB93dMSePHtttFySJ4dcAZ9YzYYc` |
| juplend | `7s1da8DduuBFqGra5bJBjpnvL5E9mGzCuMk1Qkh4or2Z` |
| onre_reserve | `45YnzauhsBM8CpUz96Djf8UG5vqq2Dua62wuW9H3jaJ5` |
| huma_reserve | `6q76D2fJxPqzQQfUBMmkb2MzT4Vg7VGe2dgXHKd33ad2` |

History starts **2026-03-30** — the date Keel's tracked-partner set aligned with this one (drift / marginfi / solend dropped, juplend tracked), so the residual matches Keel's Pioneer definition for every week shown.

## Methodology

Inherited from [`../solana-ib-dune-dash`](../solana-ib-dune-dash), back-tested against 14 weeks of Keel's published payouts:

1. **Anchor balance** per partner from `stablecoins_solana.balances` on the day before the window start (the spell's `day = D` row is the end-of-day-D balance, i.e. balance at 00:00 on D+1).
2. **Per-hour TWAP balance** = anchor + cumulative signed `stablecoins_solana.transfers` (USDS only). The transfer filter starts **at** the window start, not the day before — the anchor day already contains its own transfers (anchor-day double-count pitfall).
3. **SSR APY** from on-chain `file(bytes32("ssr"), rate)` calls on sUSDS (`0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD`, Ethereum), deduped to the last call per UTC day, honored at intra-day hour boundaries. APY = `(ray/1e27)^31536000 − 1`.
4. **Total supply** = daily `SUM(balance)` over all USDS holders, held constant within each day.
5. **Linear formula** — Sky describes the boost as continuously compounding, but historical payouts match the linear formula within pennies.

Validation: Pioneer reconstruction matches Keel's published payouts within **$300–$1,100/wk** (most of the gap is kamino TWAP error bleeding into the residual); the same engine matches stable partners (onre_reserve) to **±$0.05/wk**.

## Queries

| Query | Dune ID | Description |
|-------|---------|-------------|
| [`keel_pioneer_monthly_summary.sql`](queries/keel_pioneer_monthly_summary.sql) | [7696529](https://dune.com/queries/7696529) | Headline summary shown on the dashboard: Apr 2026 cumulative since 30 Mar, then per month, plus total |
| [`keel_pioneer_weekly_rewards.sql`](queries/keel_pioneer_weekly_rewards.sql) | [7696464](https://dune.com/queries/7696464) | Weekly history since 2026-03-30: avg Pioneer balance, total supply, share %, SSR APY, weekly + cumulative reward |
| [`keel_pioneer_current_and_past_week.sql`](queries/keel_pioneer_current_and_past_week.sql) | [7696465](https://dune.com/queries/7696465) | Single-row: past completed week + in-progress week-to-date (counters) |
| [`ssr_rate_history.sql`](queries/ssr_rate_history.sql) | [7696466](https://dune.com/queries/7696466) | SSR rate change history with APY conversion |

Queries and the dashboard are published under the **openmsc** team account. `queries/*.sql` are the committed source of truth; the live Dune queries carry the same content. Keep them in sync when editing either side.

(Earlier copies under the personal account — queries 7696448/7696450/7696451 and dashboard 214120 — are archived.)
