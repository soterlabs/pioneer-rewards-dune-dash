-- SSR Rate History — sUSDS file() boundaries
--
-- SSR (Sky Savings Rate) change history from SP-BEAM file() calls on sUSDS
-- (0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD), the rate the Keel Pioneer
-- reward applies to USDS balances.
--
-- The 4-byte selector for file(bytes32,uint256) is 0x29ae8114; the first arg
-- is bytes32("ssr"). The new rate sits at offset 37 and is a RAY-scaled
-- (1e27) per-second growth factor.
--
-- Sparse: only days containing at least one file() call appear. Multiple
-- calls on the same UTC day are deduped to the chronologically last one.

WITH file_calls AS (
  SELECT
    tr.block_time,
    tr.block_date,
    CAST(bytearray_to_uint256(substr(tr.input, 37, 32)) AS DOUBLE) AS rate_per_second_ray
  FROM ethereum.traces tr
  WHERE tr."to"          = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD
    AND substr(tr.input, 1, 4) = 0x29ae8114  -- file(bytes32, uint256)
    AND substr(tr.input, 5, 32) = 0x7373720000000000000000000000000000000000000000000000000000000000
    AND tr.success    = true
    AND tr.block_date >= DATE '2024-09-01'
),
deduped AS (
  SELECT
    block_date,
    rate_per_second_ray,
    ROW_NUMBER() OVER (PARTITION BY block_date ORDER BY block_time DESC) AS rn
  FROM file_calls
)
SELECT
  block_date                                                    AS effective_date,
  rate_per_second_ray,
  ROUND(100 * (POWER(rate_per_second_ray / 1e27, 31536000) - 1), 4) AS ssr_apy_pct
FROM deduped
WHERE rn = 1
ORDER BY block_date
