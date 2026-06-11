-- Keel Pioneer Rewards — weekly history
--
-- Weekly SSR-derived reward accruing to the Keel Pioneer cohort: all USDS
-- holders on Solana NOT in Keel's tracked-partner set.
--
--   pioneer_balance(hour) = max(0, total_solana_usds_supply − Σ tracked_partner_balances)
--   reward_hour           = pioneer_balance × ssr_apy / 8760          (linear)
--   weekly_reward         = Σ reward_hour over the Mon→Sun UTC week (168 h)
--
-- Covers every completed Mon→Sun UTC week from 2026-03-30 onward — the date
-- Keel's tracked-partner set aligned with this query's (drift / marginfi /
-- solend dropped, juplend tracked), so the residual matches Keel's Pioneer
-- definition for every week shown.
--
-- Methodology (validated to within $300–$1,100/wk vs Keel actuals — see repo):
--   * Anchor balance from `stablecoins_solana.balances` for the day before the
--     window start (end-of-day = start-of-window).
--   * Per-hour TWAP balance per tracked partner reconstructed via cumulative
--     USDS transfers (token_symbol = 'USDS'; transfer filter starts AT window
--     start — the anchor day already includes its own transfers).
--   * Intra-day SSR APY via `ethereum.traces` file() calls on sUSDS, deduped
--     to last call per day, looked up at hour-start.
--   * Daily total supply held constant within each day.

WITH
partner_addresses(partner, lookup_address) AS (
  VALUES
    ('kamino',       '9DrvZvyWh1HuAoZxvYWMvkf2XCzryCpGgHqrMjyDWpmo'),
    ('maple',        '6QbtpY2jDNcncRFmVf343NThnCdaY8gCAsYATPnYQR9g'),
    ('onre',         'FsvTiXTUFDc4aLbrov4PrvDTjXCWCniL1dxTUkZ1T2ss'),
    ('huma',         'B5WhxpGmV5BfJnRBpB93dMSePHtttFySJ4dcAZ9YzYYc'),
    ('juplend',      '7s1da8DduuBFqGra5bJBjpnvL5E9mGzCuMk1Qkh4or2Z'),
    ('onre_reserve', '45YnzauhsBM8CpUz96Djf8UG5vqq2Dua62wuW9H3jaJ5'),
    ('huma_reserve', '6q76D2fJxPqzQQfUBMmkb2MzT4Vg7VGe2dgXHKd33ad2')
),

windows AS (
  SELECT
    CAST(TIMESTAMP '2026-03-30 00:00:00'  AS TIMESTAMP) AS history_start,
    CAST(DATE_TRUNC('week', CURRENT_DATE) AS TIMESTAMP) AS history_end
),

calendar_hours AS (
  SELECT (SELECT history_start FROM windows) + (h * INTERVAL '1' HOUR) AS hr
  FROM UNNEST(SEQUENCE(
    0,
    CAST(date_diff('hour',
                   (SELECT history_start FROM windows),
                   (SELECT history_end   FROM windows)) AS BIGINT) - 1
  )) AS t(h)
),

ssr_raw AS (
  SELECT
    CAST(tr.block_time AS TIMESTAMP)         AS block_time,
    DATE(tr.block_time AT TIME ZONE 'UTC')   AS effective_date,
    CAST(bytearray_to_uint256(substr(tr.input, 37, 32)) AS DOUBLE) AS rps_ray
  FROM ethereum.traces tr
  WHERE tr."to"     = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD
    AND substr(tr.input, 1, 4)  = 0x29ae8114
    AND substr(tr.input, 5, 32) = 0x7373720000000000000000000000000000000000000000000000000000000000
    AND tr.success    = true
    AND tr.block_date >= DATE '2024-09-01'
),
ssr_deduped AS (
  SELECT block_time, rps_ray,
         ROW_NUMBER() OVER (PARTITION BY effective_date ORDER BY block_time DESC) AS rn
  FROM ssr_raw
),
ssr_boundaries AS (
  SELECT block_time AS effective_time,
         POWER(rps_ray / 1e27, 31536000) - 1 AS ssr_apy
  FROM ssr_deduped
  WHERE rn = 1
),

ssr_lookup AS (
  SELECT ch.hr, MAX(b.effective_time) AS last_boundary
  FROM calendar_hours ch
  LEFT JOIN ssr_boundaries b ON b.effective_time <= ch.hr
  GROUP BY ch.hr
),
ssr_hourly AS (
  SELECT sl.hr, sb.ssr_apy
  FROM ssr_lookup sl
  LEFT JOIN ssr_boundaries sb ON sb.effective_time = sl.last_boundary
),

partner_anchor AS (
  SELECT pa.partner,
         COALESCE(b.balance, 0) AS anchor_balance
  FROM partner_addresses pa
  LEFT JOIN stablecoins_solana.balances b
    ON b.address      = pa.lookup_address
   AND b.token_symbol = 'USDS'
   AND b.day          = CAST((SELECT history_start FROM windows) - INTERVAL '1' DAY AS DATE)
),

partner_transfers AS (
  SELECT
    pa.partner,
    CAST(t.block_time AS TIMESTAMP) AS block_time,
    CASE
      WHEN t.from_owner = pa.lookup_address AND t.to_owner = pa.lookup_address THEN 0.0
      WHEN t.from_owner = pa.lookup_address THEN -CAST(t.amount AS DOUBLE)
      WHEN t.to_owner   = pa.lookup_address THEN  CAST(t.amount AS DOUBLE)
    END AS delta
  FROM partner_addresses pa
  JOIN stablecoins_solana.transfers t
    ON (t.from_owner = pa.lookup_address OR t.to_owner = pa.lookup_address)
   AND t.token_symbol = 'USDS'
   AND t.block_month >= DATE_TRUNC('month',
                                   CAST((SELECT history_start FROM windows) AS DATE))
   AND t.block_date  >= CAST((SELECT history_start FROM windows) AS DATE)
   AND t.block_date  <  CAST((SELECT history_end FROM windows) AS DATE)
),

events AS (
  SELECT partner, (SELECT history_start FROM windows) AS t,
         anchor_balance AS delta, 0 AS kind, CAST(NULL AS TIMESTAMP) AS hr
  FROM partner_anchor
  UNION ALL
  SELECT partner, block_time AS t, delta, 1 AS kind, CAST(NULL AS TIMESTAMP) AS hr
  FROM partner_transfers
  UNION ALL
  SELECT pa.partner, ch.hr AS t, 0.0 AS delta, 2 AS kind, ch.hr AS hr
  FROM partner_addresses pa CROSS JOIN calendar_hours ch
),

events_with_balance AS (
  SELECT partner, t, hr,
         SUM(delta) OVER (PARTITION BY partner ORDER BY t, kind ROWS UNBOUNDED PRECEDING) AS balance
  FROM events
),

partner_hourly AS (
  SELECT partner, hr, balance
  FROM events_with_balance
  WHERE hr IS NOT NULL
),

daily_total_supply AS (
  SELECT day, SUM(balance) AS total_supply
  FROM stablecoins_solana.balances
  WHERE token_symbol = 'USDS'
    AND day >= CAST((SELECT history_start FROM windows) - INTERVAL '1' DAY AS DATE)
    AND day <  CAST((SELECT history_end FROM windows) AS DATE)
  GROUP BY day
),

hourly_total_supply AS (
  SELECT ch.hr, dts.total_supply
  FROM calendar_hours ch
  LEFT JOIN daily_total_supply dts ON dts.day = DATE(ch.hr)
),

tracked_hourly AS (
  SELECT hr, SUM(balance) AS tracked_total
  FROM partner_hourly
  GROUP BY hr
),

pioneer_hourly AS (
  SELECT
    hts.hr,
    hts.total_supply,
    COALESCE(th.tracked_total, 0) AS tracked_total,
    GREATEST(0.0, hts.total_supply - COALESCE(th.tracked_total, 0)) AS pioneer_balance
  FROM hourly_total_supply hts
  LEFT JOIN tracked_hourly th ON th.hr = hts.hr
),

hourly_reward AS (
  SELECT ph.hr, ph.total_supply, ph.tracked_total, ph.pioneer_balance, sh.ssr_apy,
         ph.pioneer_balance * sh.ssr_apy / 8760.0 AS reward_hour
  FROM pioneer_hourly ph
  JOIN ssr_hourly sh ON sh.hr = ph.hr
),

weekly AS (
  SELECT
    CAST(DATE_TRUNC('week', hr) AS DATE) AS week_start,
    AVG(pioneer_balance)                 AS avg_pioneer_balance,
    AVG(total_supply)                    AS avg_total_supply,
    AVG(tracked_total)                   AS avg_tracked_balance,
    AVG(ssr_apy)                         AS avg_ssr_apy,
    SUM(reward_hour)                     AS weekly_reward
  FROM hourly_reward
  GROUP BY 1
)

SELECT
  week_start,
  ROUND(avg_pioneer_balance, 2)                                  AS avg_pioneer_balance,
  ROUND(avg_total_supply, 2)                                     AS avg_total_supply,
  ROUND(avg_tracked_balance, 2)                                  AS avg_tracked_balance,
  ROUND(100 * avg_pioneer_balance / avg_total_supply, 2)         AS pioneer_share_pct,
  ROUND(100 * avg_ssr_apy, 4)                                    AS avg_ssr_apy_pct,
  ROUND(weekly_reward, 2)                                        AS weekly_reward,
  ROUND(SUM(weekly_reward) OVER (ORDER BY week_start), 2)        AS cumulative_reward
FROM weekly
ORDER BY week_start DESC
