-- ============================================================================
-- gp-data-map: Usage Examples
-- ============================================================================

-- ============================================================================
-- Example 1: Full analysis of a single table
-- ============================================================================

-- Basic analysis — one row per column
SELECT
    col_name,
    col_type,
    total_rows,
    null_count,
    null_pct,
    distinct_count,
    cardinality_ratio,
    primary_format,
    format_ratio,
    top_value,
    top_value_pct
FROM gpdm_analyze_table('public', 'orders')
ORDER BY col_idx;

-- ============================================================================
-- Example 2: Format detection for a specific column
-- ============================================================================

SELECT * FROM gpdm_detect_formats('public', 'users', 'email_field');
-- Returns: format_name, pattern, match_count, match_ratio

-- Filtered: only formats with > 10% match
SELECT * FROM gpdm_detect_formats_filtered('public', 'users', 'phone', 10.0);

-- ============================================================================
-- Example 3: Schema overview — all tables at a glance
-- ============================================================================

SELECT
    table_name,
    total_rows,
    col_count,
    text_cols,
    numeric_cols,
    date_cols,
    sample_formats
FROM gpdm_schema_overview('public')
ORDER BY total_rows DESC;

-- ============================================================================
-- Example 4: Cardinality classification
-- ============================================================================

SELECT
    col_name,
    col_type,
    total_rows,
    distinct_cnt,
    card_ratio,
    cardinality_class
FROM gpdm_cardinality_overview('public', 'orders')
ORDER BY
    CASE cardinality_class
        WHEN 'UNIQUE' THEN 1
        WHEN 'HIGH' THEN 2
        WHEN 'MEDIUM' THEN 3
        WHEN 'LOW' THEN 4
    END,
    distinct_cnt DESC;

-- ============================================================================
-- Example 5: Generate synthetic data
-- ============================================================================

-- Generate 5000 synthetic rows
SELECT gpdm_generate_synthetic(
    'public',          -- source schema
    'customers',       -- source table
    'public',          -- target schema
    'customers_fake',  -- target table name
    5000               -- row count
);

-- Verify: compare distributions
SELECT
    'production' AS source, col_name, null_count, distinct_count
FROM gpdm_analyze_table('public', 'customers')
UNION ALL
SELECT
    'synthetic' AS source, col_name, null_count, distinct_count
FROM gpdm_analyze_table('public', 'customers_fake')
ORDER BY col_name, source;

-- ============================================================================
-- Example 6: Numeric distribution comparison
-- ============================================================================

-- Production stats
SELECT
    col_name,
    num_min,
    num_max,
    num_avg,
    num_median,
    num_stddev
FROM gpdm_analyze_table('public', 'orders')
WHERE col_type = 'numeric';

-- Synthetic stats
SELECT
    col_name,
    num_min,
    num_max,
    num_avg,
    num_median,
    num_stddev
FROM gpdm_analyze_table('public', 'orders_fake')
WHERE col_type = 'numeric';

-- ============================================================================
-- Example 7: Top values for low-cardinality columns
-- ============================================================================

SELECT * FROM gpdm_top_values('public', 'orders', 'status', 10);
-- Returns: val, cnt, pct — top 10 status values

SELECT * FROM gpdm_top_values('public', 'orders', 'country', 20);

-- ============================================================================
-- Example 8: Length distribution for text columns
-- ============================================================================

SELECT * FROM gpdm_length_distribution('public', 'users', 'username', 10);
-- Returns: bucket ranges with counts and percentages

-- ============================================================================
-- Example 9: Identify columns needing attention
-- ============================================================================

-- Columns with high null rate
SELECT col_name, null_pct
FROM gpdm_analyze_table('public', 'orders')
WHERE null_pct > 30
ORDER BY null_pct DESC;

-- Unique/high-cardinality columns (good candidates for synthetic UUID replacement)
SELECT col_name, distinct_count, cardinality_ratio
FROM gpdm_analyze_table('public', 'users')
WHERE cardinality_ratio > 95;

-- ============================================================================
-- Example 10: Noise function demos
-- ============================================================================

-- String noise: shuffle characters
SELECT
    gpdm_noise_string('abc123def', 0.1) AS shuffled;
-- Result: e.g., 'a3c1b2efd'

-- Numeric noise: perturb with clamping
SELECT
    gpdm_noise_numeric(100.0, 0, 1000, 0.05) AS perturbed;
-- Result: e.g., 97.3 (within ±5% of 100)

-- Date noise: shift by random days
SELECT
    gpdm_noise_date(
        '2024-06-15 10:30:00'::timestamp,
        '2024-01-01'::timestamp,
        '2024-12-31'::timestamp,
        0.05
    ) AS shifted;
-- Result: date shifted by up to ±5% of the range
