-- Keel Pioneer Rewards — current + past week
--
-- Single-row summary of the SSR-derived reward accruing to the Keel Pioneer
-- cohort (all USDS holders on Solana not in Keel's tracked-partner set) for:
--   * past_week    — the most recent fully-completed Mon→Sun UTC week (168 h)
--   * current_week — the in-progress week, Monday 00:00 UTC up to the most
--                    recently completed UTC hour
--
--   pioneer_balance(hour) = max(0, total_solana_usds_supply − Σ tracked_partner_balances)
--   reward_hour           = pioneer_balance × ssr_apy / 8760          (linear)
--
-- If today's daily supply snapshot hasn't landed yet, the most recent
-- available day's total supply is used for any NULL hours.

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
    CAST(DATE_TRUNC('week', CURRENT_DATE) - INTERVAL '7' DAY AS TIMESTAMP)      AS past_start,
    CAST(DATE_TRUNC('week', CURRENT_DATE)                    AS TIMESTAMP)      AS current_start,
    CAST(DATE_TRUNC('hour', CAST(CURRENT_TIMESTAMP AS TIMESTAMP)) AS TIMESTAMP) AS current_end
),

past_hours AS (
  SELECT (SELECT past_start FROM windows) + (h * INTERVAL '1' HOUR) AS hr,
         'past_week' AS window_label
  FROM UNNEST(SEQUENCE(0, 167)) AS t(h)
),

current_hours AS (
  SELECT (SELECT current_start FROM windows) + (h * INTERVAL '1' HOUR) AS hr,
         'current_week_so_far' AS window_label
  FROM UNNEST(SEQUENCE(
    0,
    GREATEST(CAST(date_diff('hour',
                            (SELECT current_start FROM windows),
                            (SELECT current_end   FROM windows)) AS BIGINT) - 1, -1)
  )) AS t(h)
),

calendar_hours AS (
  SELECT hr, window_label FROM past_hours
  UNION ALL
  SELECT hr, window_label FROM current_hours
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
   AND b.day          = CAST((SELECT past_start FROM windows) - INTERVAL '1' DAY AS DATE)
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
                                   CAST((SELECT past_start FROM windows) AS DATE))
   AND t.block_date  >= CAST((SELECT past_start FROM windows) AS DATE)
),

events AS (
  SELECT partner, (SELECT past_start FROM windows) AS t,
         anchor_balance AS delta, 0 AS kind, CAST(NULL AS TIMESTAMP) AS hr,
         CAST(NULL AS VARCHAR) AS window_label
  FROM partner_anchor
  UNION ALL
  SELECT partner, block_time AS t, delta, 1 AS kind, CAST(NULL AS TIMESTAMP) AS hr,
         CAST(NULL AS VARCHAR) AS window_label
  FROM partner_transfers
  UNION ALL
  SELECT pa.partner, ch.hr AS t, 0.0 AS delta, 2 AS kind, ch.hr AS hr,
         ch.window_label
  FROM partner_addresses pa CROSS JOIN calendar_hours ch
),

events_with_balance AS (
  SELECT partner, t, hr, window_label,
         SUM(delta) OVER (PARTITION BY partner ORDER BY t, kind ROWS UNBOUNDED PRECEDING) AS balance
  FROM events
),

partner_hourly AS (
  SELECT partner, hr, window_label, balance
  FROM events_with_balance
  WHERE hr IS NOT NULL
),

daily_total_supply AS (
  SELECT day, SUM(balance) AS total_supply
  FROM stablecoins_solana.balances
  WHERE token_symbol = 'USDS'
    AND day >= CAST((SELECT past_start FROM windows) - INTERVAL '1' DAY AS DATE)
  GROUP BY day
),

latest_supply AS (
  SELECT total_supply AS supply
  FROM daily_total_supply
  ORDER BY day DESC
  LIMIT 1
),

hourly_total_supply AS (
  SELECT ch.hr, ch.window_label,
         COALESCE(dts.total_supply, ls.supply) AS total_supply
  FROM calendar_hours ch
  LEFT JOIN daily_total_supply dts ON dts.day = DATE(ch.hr)
  CROSS JOIN latest_supply ls
),

tracked_hourly AS (
  SELECT hr, SUM(balance) AS tracked_total
  FROM partner_hourly
  GROUP BY hr
),

pioneer_hourly AS (
  SELECT
    hts.hr, hts.window_label,
    hts.total_supply,
    COALESCE(th.tracked_total, 0) AS tracked_total,
    GREATEST(0.0, hts.total_supply - COALESCE(th.tracked_total, 0)) AS pioneer_balance
  FROM hourly_total_supply hts
  LEFT JOIN tracked_hourly th ON th.hr = hts.hr
),

hourly_reward AS (
  SELECT ph.window_label, ph.total_supply, ph.tracked_total, ph.pioneer_balance, sh.ssr_apy,
         ph.pioneer_balance * sh.ssr_apy / 8760.0 AS reward_hour
  FROM pioneer_hourly ph
  JOIN ssr_hourly sh ON sh.hr = ph.hr
),

windowed AS (
  SELECT window_label,
         AVG(pioneer_balance) AS avg_pioneer_balance,
         AVG(total_supply)    AS avg_total_supply,
         SUM(reward_hour)     AS reward,
         COUNT(*)             AS hours_counted
  FROM hourly_reward
  GROUP BY 1
)

SELECT
  ROUND(MAX(CASE WHEN window_label = 'past_week' THEN avg_pioneer_balance END), 2)             AS past_week_avg_pioneer_balance,
  ROUND(MAX(CASE WHEN window_label = 'past_week' THEN reward              END), 2)             AS past_week_reward,
  ROUND(MAX(CASE WHEN window_label = 'past_week'
                 THEN 100 * avg_pioneer_balance / avg_total_supply        END), 2)             AS past_week_pioneer_share_pct,
  ROUND(MAX(CASE WHEN window_label = 'current_week_so_far' THEN avg_pioneer_balance END), 2)   AS current_week_avg_pioneer_balance,
  ROUND(MAX(CASE WHEN window_label = 'current_week_so_far' THEN reward              END), 2)   AS current_week_reward_so_far,
  COALESCE(MAX(CASE WHEN window_label = 'current_week_so_far' THEN hours_counted END), 0)      AS current_week_hours
FROM windowed
